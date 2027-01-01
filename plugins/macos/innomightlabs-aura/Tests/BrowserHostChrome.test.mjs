import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { once, EventEmitter } from 'node:events';
import { mkdtemp, rm, access, mkdir, writeFile, readFile, readdir } from 'node:fs/promises';
import { execFileSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createRequire } from 'node:module';
import { BrowserHost } from '../Sources/Aura/Resources/aura-browser-host.mjs';

// Opt-in: use the consent-installed engine, or a temporary pinned install. Never downloads a browser.
// AURA_BROWSER_ENGINE_DIR=/path/containing/node_modules node --test Tests/BrowserHostChrome.test.mjs
const engine = process.env.AURA_BROWSER_ENGINE_DIR;
const chrome = engine && join(engine, 'chromium/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing');
let available = false;
if (engine) {
  try {
    await access(chrome);
    const require = createRequire(join(engine, 'package.json'));
    available = !!require('playwright-core').chromium;
  } catch { /* Explicit skip when Chrome or the consent-installed engine is absent. */ }
}
const listen = async server => { server.listen(0, '127.0.0.1'); await once(server, 'listening'); return `http://127.0.0.1:${server.address().port}`; };
const pacing = { moveSeconds: 0, steps: 1, typeDelayMs: 0 };
async function waitForErrorPage(page) {
  // PW's navigation waiter rejects on the blocked request before Chromium commits its error page.
  for (let i = 0; i < 250; i++) {
    if (page.url() === 'chrome-error://chromewebdata/') return;
    await new Promise(resolve => setTimeout(resolve, 20));
  }
  assert.fail('Chromium did not commit the blocked-navigation error document');
}

test('real pinned engine: blank launch, redirect hops refused before they are sent, subframes, credential fields',
  { skip: !available, timeout: 60000 }, async t => {
    const previousCwd = process.cwd(), directory = await mkdtemp(join(tmpdir(), 'aura-browser-host-chrome-'));
    const requests = [], events = [];
    const external = createServer((request, response) => {
      requests.push(request.url);
      response.setHeader('Content-Type', 'text/html');
      response.end('<html><body>Local external-origin fixture</body></html>');
    });
    const other = await listen(external);
    let startRequests = 0, base;
    const site = createServer((request, response) => {
      if (request.url === '/redirect-one') { response.writeHead(302, { Location: `${base}/redirect-two` }); response.end(); }
      else if (request.url === '/redirect-two') { response.writeHead(307, { Location: `${other}/blocked-hop` }); response.end(); }
      else if (request.url === '/post-redirect') { response.writeHead(307, { Location: `${other}/blocked-post` }); response.end(); }
      else {
        if (request.url === '/start') startRequests++;
        response.setHeader('Content-Type', 'text/html');
        // localhost versus 127.0.0.1 exercises a cross-site (out-of-process) iframe, not just a different port.
        response.end(request.url === '/frames' ? `<iframe src="${other.replace('127.0.0.1', 'localhost')}/frame"></iframe>` :
          '<html><body><span id="identity">Email address</span><span id="description">Account</span><input id="f1" aria-labelledby="description identity"></body></html>');
      }
    });
    base = await listen(site);
    const notifications = new EventEmitter();
    const host = new BrowserHost(event => { events.push(event); notifications.emit(event.event, event); });
    t.after(async () => {
      await host.close().catch(() => {});
      site.closeAllConnections(); external.closeAllConnections();
      await Promise.all([new Promise(resolve => site.close(resolve)), new Promise(resolve => external.close(resolve))]);
      process.chdir(previousCwd);
      await rm(directory, { recursive: true, force: true });
    });
    process.chdir(engine);
    // A fresh profile misses the Restore pages bubble left by an interrupted prior session.
    const profile = join(directory, 'profile');
    await mkdir(join(profile, 'Default'), { recursive: true });
    await writeFile(join(profile, 'Default', 'Preferences'), JSON.stringify({ profile: { exit_type: 'Crashed', exited_cleanly: false } }));
    const session = await host.launch({ executablePath: chrome, profileDir: profile, startURL: `${base}/start`,
      allowedOrigins: [base], window: { width: 1280, height: 800 } });
    assert.ok(session.chromePid > 0);
    const commandLine = execFileSync('/bin/ps', ['-p', String(session.chromePid), '-o', 'args='], { encoding: 'utf8' });
    assert.match(commandLine, /(?:^|\s)--hide-crash-restore-bubble(?:\s|$)/);
    assert.equal(host.page.url(), 'about:blank');
    assert.equal(startRequests, 0, 'launch must not visit startURL');

    await host.perform({ action: 'goto', url: `${base}/start` }, pacing);
    await assert.rejects(host.perform({ action: 'goto', url: `${base}/redirect-one` }, pacing));
    await waitForErrorPage(host.page);
    assert.equal(requests.includes('/blocked-hop'), false, 'external redirect hop reached the server');
    assert.ok(events.some(e => e.event === 'navigationRefused' && e.url === `${other}/blocked-hop`));
    await host.perform({ action: 'goto', url: `${base}/start` }, pacing);
    // A 307 must not send the original POST body to a disallowed origin either.
    const postBlocked = once(notifications, 'navigationRefused');
    await host.page.evaluate(() => {
      const form = document.createElement('form'); form.method = 'POST'; form.action = '/post-redirect';
      document.body.append(form); form.submit();
    });
    assert.equal((await postBlocked)[0].url, `${other}/blocked-post`);
    await waitForErrorPage(host.page);
    assert.equal(requests.includes('/blocked-post'), false);

    const frameLoaded = new Promise(resolve => external.on('request', request => { if (request.url === '/frame') resolve(); }));
    await host.perform({ action: 'goto', url: `${base}/frames` }, pacing);
    await frameLoaded;
    assert.ok(requests.includes('/frame'), 'HTTP(S) subframes must load');
    await host.perform({ action: 'goto', url: `${base}/start` }, pacing);
    const target = { candidates: [{ css: '#f1' }] };
    await assert.rejects(host.perform({ action: 'fill', target, value: { literal: 'non-secret-test-value' } }, pacing), { code: 'sensitiveInput' });
    await host.page.locator('#f1').focus();
    await assert.rejects(host.perform({ action: 'press', key: 'Enter' }, pacing), { code: 'sensitiveInput' });
    assert.equal(await host.page.locator('#f1').inputValue(), '');

    const deniedPopup = host.context.waitForEvent('page');
    await host.page.evaluate(url => window.open(url), `${other}/popup-denied`);
    const denied = await deniedPopup;
    if (!denied.isClosed()) await denied.waitForEvent('close');
    assert.equal(requests.includes('/popup-denied'), false, 'a refused popup must not issue a document request');

    // An allowed one is where the work goes on, until it closes.
    const main = host.page;
    const allowed = host.context.waitForEvent('page');
    await host.page.evaluate(url => window.open(url), `${base}/popup-allowed`);
    const popup = await allowed;
    await popup.waitForLoadState();
    await waitFor(() => host.page === popup, 'the popup is the page worked on');
    assert.equal((await host.inspect()).url, `${base}/popup-allowed`);
    await popup.close();
    await waitFor(() => host.page === main, 'back to the page that opened it');
  });

async function waitFor(condition, what) {
  for (let i = 0; i < 100 && !condition(); i++) await new Promise(resolve => setTimeout(resolve, 20));
  assert.ok(condition(), what);
}

// Width and height from a JPEG's frame header.
function jpegSize(data) {
  for (let i = 2; i < data.length - 9; i += 2 + data.readUInt16BE(i + 2)) {
    if (data[i + 1] === 0xc0 || data[i + 1] === 0xc2) return [data.readUInt16BE(i + 7), data.readUInt16BE(i + 5)];
  }
}

test('a take is filmed hidden at 4K, keeps filming across sites, and glides down a page that grows late',
  { skip: !available, timeout: 60000 }, async t => {
    const previousCwd = process.cwd(), directory = await mkdtemp(join(tmpdir(), 'aura-frames-'));
    const site = createServer((request, response) => {
      response.setHeader('Content-Type', 'text/html');
      response.end(request.url === '/late'
        ? '<body style="margin:0">Loading<script>setTimeout(() => { document.body.innerHTML = "<div style=height:4000px>Late</div>"; }, 700)</script>'
        : '<body style="margin:0;background:#247">Short');
    });
    const base = await listen(site), other = base.replace('127.0.0.1', 'localhost');
    const host = new BrowserHost();
    t.after(async () => {
      await host.close().catch(() => {});
      site.closeAllConnections(); await new Promise(resolve => site.close(resolve));
      process.chdir(previousCwd); await rm(directory, { recursive: true, force: true });
    });
    process.chdir(engine);
    const frames = join(directory, 'frames');
    await mkdir(frames);
    await host.launch({ executablePath: chrome, profileDir: join(directory, 'profile'), startURL: base,
      allowedOrigins: [base, other], window: { width: 1440, height: 810 }, scale: 8 / 3 });
    await host.perform({ action: 'goto', url: base }, pacing);
    assert.doesNotMatch(await host.page.evaluate(() => navigator.userAgent), /Headless/);
    await host.startFrames({ dir: frames });

    const newest = async () => {
      await new Promise(resolve => setTimeout(resolve, 500));
      const files = (await readdir(frames)).filter(name => name.endsWith('.jpg')).sort();
      return { count: files.length, name: files.at(-1) };
    };
    const first = await newest();
    assert.deepEqual(jpegSize(await readFile(join(frames, first.name))), [3840, 2160]);

    await host.perform({ action: 'goto', url: `${other}/late` }, pacing);
    const moved = await newest();
    assert.ok(moved.count > first.count, 'frames keep coming after moving to another site');

    await host.perform({ action: 'goto', url: `${base}/late` }, pacing);
    const before = (await newest()).count;
    await host.perform({ action: 'scroll', to: { x: 0, y: 2000 } }, { moveSeconds: 0.5, steps: 1, typeDelayMs: 0 });
    assert.equal(await host.page.evaluate(() => Math.round(scrollY)), 2000);
    assert.ok((await newest()).count - before > 15, 'the scroll is filmed as movement, not a jump');

    await host.perform({ action: 'goto', url: base }, pacing);
    await assert.rejects(host.perform({ action: 'scroll', to: { x: 0, y: 500 } }, pacing), { code: 'scrollPositionNotReached' });
  });

test('serves written pages to itself only, and holds their animations until filming starts',
  { skip: !available, timeout: 60000 }, async t => {
    const previousCwd = process.cwd(), directory = await mkdtemp(join(tmpdir(), 'aura-pages-'));
    const pages = join(directory, 'pages'), frames = join(directory, 'frames');
    await mkdir(pages); await mkdir(frames);
    await writeFile(join(directory, 'secret.html'), 'outside the folder');
    await writeFile(join(pages, 'slide.css'), 'h1 { animation: rise 2s both } @keyframes rise { from { opacity: 0 } }');
    await writeFile(join(pages, 'slide.html'), '<link rel="stylesheet" href="slide.css"><h1>Hello</h1><input type="password">');
    const host = new BrowserHost();
    t.after(async () => {
      await host.close().catch(() => {});
      process.chdir(previousCwd); await rm(directory, { recursive: true, force: true });
    });
    process.chdir(engine);
    const slide = 'https://pages.aura.invalid/slide.html';
    await host.launch({ executablePath: chrome, profileDir: join(directory, 'profile'), startURL: slide,
      allowedOrigins: ['https://pages.aura.invalid'], window: { width: 1440, height: 810 }, scale: 8 / 3, pagesDir: pages });
    await host.perform({ action: 'goto', url: slide }, pacing);
    const opacity = () => host.page.evaluate(() => Number(getComputedStyle(document.querySelector('h1')).opacity));

    await new Promise(resolve => setTimeout(resolve, 600));
    await host.startFrames({ dir: frames });
    await new Promise(resolve => setTimeout(resolve, 600));
    assert.equal(await opacity(), 0, 'held at the first frame, however long it has been');
    await host.play();
    await new Promise(resolve => setTimeout(resolve, 2300));
    assert.equal(await opacity(), 1);
    assert.ok((await readdir(frames)).length > 30, 'the animation is filmed');

    for (const path of ['missing.html', '..%2Fsecret.html', 'slide.sh']) {
      await host.page.goto(`https://pages.aura.invalid/${path}`);
      assert.equal(await host.page.locator('body').innerText(), 'Not found', path);
    }
    // No saved sign-in is ever offered to a page the agent wrote.
    await host.perform({ action: 'goto', url: slide }, pacing);
    await assert.rejects(host.signIn({ username: 'me', password: 'secret', host: 'pages.aura.invalid' }), { code: 'signInHostChanged' });
    assert.equal(await host.page.locator('input').inputValue(), '');
  });

test('draws a diagram and a whiteboard part by part, by name',
  { skip: !available, timeout: 90000 }, async t => {
    const previousCwd = process.cwd(), directory = await mkdtemp(join(tmpdir(), 'aura-draw-'));
    const pages = join(directory, 'pages');
    await mkdir(pages);
    const page = (library, kind, definition) => `<body><script src="aura/${library}"></script><script src="aura/stage.js"></script>` +
      `<script type="application/json" id="aura-definition">${JSON.stringify(definition)}</script><script>AuraStage.${kind}()</script>`;
    await writeFile(join(pages, 'flow.html'), page('mermaid.min.js', 'diagram',
      { source: 'flowchart LR\n subgraph cloud\n  my_api[API] --> db[(Data)]\n end\n user -->|asks| my_api' }));
    await writeFile(join(pages, 'sequence.html'), page('mermaid.min.js', 'diagram',
      { source: 'sequenceDiagram\n participant U as User\n participant A as Agent\n U->>A: Ask\n A-->>U: Answer' }));
    await writeFile(join(pages, 'board.html'), page('rough.js', 'board', { items: [
      { id: 'a', kind: 'box', x: 100, y: 300, label: 'A' }, { id: 'b', kind: 'box', x: 150, y: 340, label: 'B' },
      { id: 'go', kind: 'arrow', from: 'a', to: 'missing' }] }));
    await writeFile(join(pages, 'broken.html'), page('mermaid.min.js', 'diagram', { source: 'flowchart LR\n a --> ((' }));
    await writeFile(join(pages, 'slide.html'), '<h1 data-draw="heading">Hello</h1><p>Always here</p>');
    const host = new BrowserHost();
    t.after(async () => {
      await host.close().catch(() => {});
      process.chdir(previousCwd); await rm(directory, { recursive: true, force: true });
    });
    process.chdir(engine);
    const base = 'https://pages.aura.invalid';
    await host.launch({ executablePath: chrome, profileDir: join(directory, 'profile'), startURL: `${base}/flow.html`,
      allowedOrigins: [base], window: { width: 1440, height: 810 }, pagesDir: pages, scale: 8 / 3 });
    const open = async name => { await host.perform({ action: 'goto', url: `${base}/${name}.html` }, pacing); return host.drawing(); };
    const hidden = () => host.page.evaluate(() => [...document.querySelectorAll('[style*="visibility: hidden"]')].length);

    // At the scale a take is filmed, where a long label used to be clipped.
    await writeFile(join(pages, 'long.html'), page('mermaid.min.js', 'diagram',
      { source: 'flowchart LR\n api["Customer\'s REST API"] --> b["A considerably longer description of the next part"]' }));
    assert.deepEqual((await open('long')).problems, []);
    // SVG text, which is painted as measured; HTML labels in a scaled drawing lose their last letters.
    assert.equal(await host.page.evaluate(() => document.querySelectorAll('foreignObject').length), 0);
    const overflowing = await host.page.evaluate(() => [...document.querySelectorAll('g.node')].filter(node => {
      const text = node.querySelector('text').getBoundingClientRect(), box = node.getBoundingClientRect();
      return text.left < box.left - 1 || text.right > box.right + 1;
    }).length);
    assert.equal(overflowing, 0);
    const flow = await open('flow');
    assert.deepEqual([...flow.ids].sort(), ['cloud', 'db', 'my_api', 'my_api->db', 'user', 'user->my_api']);
    assert.deepEqual(flow.problems, []);
    await host.stage({ shown: ['user'], drawn: ['my_api', 'user->my_api'] });
    const before = await hidden();
    assert.ok(before >= 4, 'everything but what is shown waits');
    const words = () => host.page.evaluate(() => [...document.querySelectorAll('svg text')]
      .filter(t => t.textContent.trim() && getComputedStyle(t).visibility === 'visible').map(t => t.textContent.trim()));
    assert.deepEqual(await words(), ['user'], 'an arrow\'s label waits with its arrow');
    const { rect } = await host.perform({ action: 'draw', ids: ['my_api', 'user->my_api'], seconds: 0.4 }, pacing);
    assert.ok(rect.width > 100 && rect.height > 0);
    assert.ok(await hidden() < before);
    assert.ok((await words()).includes('asks'));
    await host.perform({ action: 'trace', ids: ['user->my_api', 'db'], seconds: 0.4 }, pacing);
    await assert.rejects(host.perform({ action: 'draw', ids: ['nothing'] }, pacing), { code: 'drawingNotFound' });
    await assert.rejects(host.stage({ shown: [], drawn: ['nothing'] }), { code: 'drawingNotFound' });

    assert.deepEqual([...(await open('sequence')).ids].sort(), ['A', 'U', 'm1', 'm2']);
    const board = await open('board');
    assert.deepEqual(board.ids, ['a', 'b']);
    assert.ok(board.problems.some(p => p.includes('a and b overlap')));
    assert.ok(board.problems.some(p => p.includes('missing')));
    assert.match((await open('broken')).problems[0], /could not be made/);
    assert.deepEqual((await open('slide')).ids, ['heading'], 'any written page can be drawn');
    await host.stage({ shown: [], drawn: ['heading'] });
    assert.equal(await host.page.locator('h1').isVisible(), false);
    assert.equal(await host.page.locator('p').isVisible(), true);
  });

test('keeps a small live picture while hidden, and goes on doing so while it films at full size',
  { skip: !available, timeout: 60000 }, async t => {
    const previousCwd = process.cwd(), directory = await mkdtemp(join(tmpdir(), 'aura-live-'));
    const site = createServer((request, response) => {
      response.setHeader('Content-Type', 'text/html');
      response.end(`<body style="margin:0;height:100vh;background:${request.url === '/red' ? '#c00' : '#00c'}">`);
    });
    const base = await listen(site);
    const host = new BrowserHost();
    t.after(async () => {
      await host.close().catch(() => {});
      site.closeAllConnections(); await new Promise(resolve => site.close(resolve));
      process.chdir(previousCwd); await rm(directory, { recursive: true, force: true });
    });
    process.chdir(engine);
    const preview = join(directory, 'live.jpg'), frames = join(directory, 'frames');
    await mkdir(frames);
    await host.launch({ executablePath: chrome, profileDir: join(directory, 'profile'), startURL: base,
      allowedOrigins: [base], window: { width: 1440, height: 810 }, scale: 1, preview });
    const look = async () => { await new Promise(resolve => setTimeout(resolve, 600)); return readFile(preview); };

    await host.perform({ action: 'goto', url: `${base}/red` }, pacing);
    const red = await look();
    assert.deepEqual(jpegSize(red), [1440, 810]);
    await host.perform({ action: 'goto', url: `${base}/blue` }, pacing);
    assert.notDeepEqual(await look(), red, 'it follows the page');

    await host.startFrames({ dir: frames });
    await host.perform({ action: 'goto', url: `${base}/red` }, pacing);
    const filming = await look();
    const newest = (await readdir(frames)).filter(name => name.endsWith('.jpg')).sort().at(-1);
    assert.deepEqual(jpegSize(await readFile(join(frames, newest))), [1440, 810], 'the take is at its own size');
    assert.deepEqual(jpegSize(filming), [1440, 810], 'the same picture serves as the preview');
    await assert.rejects(host.startFrames({ dir: frames }), { code: 'invalidFrames' });
  });

test('signs in on a two-page or one-page form, only on the host it was shown, and clears the session',
  { skip: !available, timeout: 60000 }, async t => {
    const previousCwd = process.cwd(), directory = await mkdtemp(join(tmpdir(), 'aura-signin-'));
    const posted = [];
    const site = createServer((request, response) => {
      response.setHeader('Content-Type', 'text/html');
      const url = new URL(request.url, 'http://x');
      if (request.method === 'POST') {
        let body = '';
        request.on('data', chunk => { body += chunk; });
        request.on('end', () => {
          posted.push(new URLSearchParams(body));
          response.writeHead(302, { 'Set-Cookie': 'session=1; Path=/', Location: '/home' }); response.end();
        });
        return;
      }
      if (url.pathname === '/home') { response.end(request.headers.cookie ? '<nav>Dashboard</nav>' : 'signed out'); return; }
      response.end(`<form method="post"><input type="text" name="search" style="display:none">
        <input type="text" name="username"><input type="password" name="password">
        <input type="submit" value="Sign in"></form>`);
    });
    const base = await listen(site);
    const other = base.replace('127.0.0.1', 'localhost');
    const host = new BrowserHost();
    t.after(async () => {
      await host.close().catch(() => {});
      site.closeAllConnections(); await new Promise(resolve => site.close(resolve));
      process.chdir(previousCwd); await rm(directory, { recursive: true, force: true });
    });
    process.chdir(engine);
    await host.launch({ executablePath: chrome, profileDir: join(directory, 'profile'), startURL: base,
      allowedOrigins: [base, other], window: { width: 1280, height: 800 } });
    await host.perform({ action: 'goto', url: `${base}/login` }, pacing);
    const form = await host.signInForm();
    assert.equal(form.host, new URL(base).host);

    // A page that moved elsewhere gets nothing typed into it.
    await host.perform({ action: 'goto', url: `${other}/login` }, pacing);
    await assert.rejects(host.signIn({ username: 'me', password: 'secret', host: form.host }), { code: 'signInHostChanged' });
    assert.equal(await host.page.locator('input[type=password]').inputValue(), '');

    await host.perform({ action: 'goto', url: `${base}/login` }, pacing);
    await host.signIn({ username: 'me@example.com', password: 'secret value', host: form.host });
    assert.equal((await host.check({ visible: { css: 'nav' } }, 10)).satisfied, true);
    assert.equal(posted.length, 1);
    assert.equal(posted[0].get('username'), 'me@example.com');
    assert.equal(posted[0].get('password'), 'secret value');

    await host.clearSession();
    await host.perform({ action: 'goto', url: `${base}/home` }, pacing);
    assert.equal((await host.check({ visible: { css: 'nav' } }, 1)).satisfied, false, 'signed out again');
  });

test('says what a sign-in form asks for, fills each part and presses its button', { skip: !available, timeout: 60000 }, async t => {
  const previousCwd = process.cwd(), directory = await mkdtemp(join(tmpdir(), 'aura-signin-'));
  let posted = '';
  const site = createServer((request, response) => {
    let body = '';
    request.on('data', chunk => { body += chunk; });
    request.on('end', () => {
      response.setHeader('content-type', 'text/html');
      if (request.method === 'POST') { posted = body; return response.end('<p>Welcome</p>'); }
      // The button, not Enter, names how it was submitted.
      response.end(`<form method="post" action="/in">
        <label>Workspace <input name="workspace"></label>
        <label>Email <input type="email" name="email"></label>
        <label>Password <input type="password" name="password"></label>
        <input type="search" name="q" style="display:none">
        <button name="how" value="button">Sign in</button></form>`);
    });
  });
  await new Promise(resolve => site.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${site.address().port}`;
  const host = new BrowserHost(() => {});
  t.after(async () => { await host.close(); site.close(); process.chdir(previousCwd); await rm(directory, { recursive: true, force: true }); });
  process.chdir(engine);
  await host.launch({ profileDir: join(directory, 'profile'), executablePath: chrome, startURL: base,
    window: { width: 1280, height: 720 }, allowedOrigins: [base], scale: 1 });
  await host.perform({ action: 'goto', url: `${base}/login` }, pacing);

  const form = await host.signInForm();
  assert.deepEqual(form.fields.map(f => [f.kind, f.label]),
    [['text', 'Workspace'], ['username', 'Email'], ['password', 'Password']]);
  await host.signIn({ username: 'me@example.com', password: 'not-a-real-one', host: form.host, others: { Workspace: 'acme' } });
  await waitFor(() => posted !== '', 'the form was submitted');
  assert.deepEqual(Object.fromEntries(new URLSearchParams(posted)),
    { workspace: 'acme', email: 'me@example.com', password: 'not-a-real-one', q: '', how: 'button' });
});

test('with the person’s shared profile, signs out of only the site being worked on, and never a kept one',
  { skip: !available, timeout: 60000 }, async t => {
    const previousCwd = process.cwd(), directory = await mkdtemp(join(tmpdir(), 'aura-signout-'));
    const site = createServer((request, response) => { response.setHeader('content-type', 'text/html'); response.end('<p>ok</p>'); });
    const base = await listen(site);
    const host = new BrowserHost(() => {});
    t.after(async () => { await host.close(); site.close(); process.chdir(previousCwd); await rm(directory, { recursive: true, force: true }); });
    process.chdir(engine);
    await host.launch({ executablePath: chrome, profileDir: join(directory, 'profile'), startURL: base,
      window: { width: 1280, height: 720 }, allowedOrigins: [base], scale: 1 });
    // Set after launch: the flag also turns off the mock keychain, which a test must not do.
    host.personal = true;
    host.keep = ['google.com'];
    host.startURL = 'https://app.shop.example/in';
    const cookie = domain => ({ name: 'session', value: '1', domain, path: '/', secure: true, expires: -1 });
    await host.context.addCookies(['app.shop.example', '.shop.example', 'other.example', '.google.com', 'mail.google.com'].map(cookie));
    const domains = async () => (await host.context.cookies()).map(c => c.domain).sort();

    await host.clearSession();
    assert.deepEqual(await domains(), ['.google.com', 'mail.google.com', 'other.example']);

    host.startURL = 'https://mail.google.com/mail';
    await host.clearSession();
    assert.deepEqual(await domains(), ['.google.com', 'mail.google.com', 'other.example']);
  });

test('real pinned engine: the person uses the page by picture, click and key, popups included, until they hand it back',
  { skip: !available, timeout: 60000 }, async t => {
    const previousCwd = process.cwd(), directory = await mkdtemp(join(tmpdir(), 'aura-browser-host-steer-'));
    const at = 'position:absolute;width:200px;height:40px';
    const site = createServer((request, response) => {
      response.setHeader('Content-Type', 'text/html');
      response.end(request.url === '/popup'
        ? `<body style="margin:0"><button style="${at};left:0;top:0" onclick="window.close()">Done</button></body>`
        : `<body style="margin:0;height:3000px"><input id="code" style="${at};left:100px;top:100px">
          <button style="${at};left:100px;top:200px" onclick="window.open('/popup')">Sign in with</button></body>`);
    });
    const base = await listen(site);
    const frames = [];
    const host = new BrowserHost(event => { if (event.event === 'frame') frames.push(event); });
    t.after(async () => {
      await host.close().catch(() => {});
      site.closeAllConnections(); await new Promise(resolve => site.close(resolve));
      process.chdir(previousCwd);
      await rm(directory, { recursive: true, force: true });
    });
    process.chdir(engine);
    await host.launch({ executablePath: chrome, profileDir: join(directory, 'profile'), startURL: `${base}/`,
      allowedOrigins: [base], window: { width: 1000, height: 600 }, scale: 1, preview: join(directory, 'live.jpg') });
    await host.perform({ action: 'goto', url: `${base}/` }, pacing);
    const until = async (what, check) => {
      for (let i = 0; i < 250; i++) { if (await check()) return; await new Promise(resolve => setTimeout(resolve, 20)); }
      assert.fail(`never ${what}`);
    };
    const click = async (x, y) => {
      for (const kind of ['down', 'up']) await host.input({ kind, x: x / 1000, y: y / 600, button: 'left', clicks: 1 });
    };
    const value = () => host.page.locator('#code').inputValue();

    await click(150, 120);
    assert.equal(await host.page.evaluate(() => document.activeElement.id), '', 'nothing gets in before they have it');

    await host.perform({ action: 'goto', url: `${base}/?state=abc` }, pacing);
    assert.equal(host.address().url, `${base}/?state=abc`, 'the whole address, to reopen');
    await host.perform({ action: 'goto', url: `${base}/` }, pacing);

    await host.steer({ on: true });
    await until('sent a picture', () => frames.length > 0);
    assert.equal(frames.at(-1).url, `${base}/`);
    assert.equal(Buffer.from(frames.at(-1).data, 'base64').subarray(0, 2).toString('hex'), 'ffd8');

    await click(150, 120);
    for (const character of 'a1@€') await host.input({ kind: 'type', text: character });
    await host.input({ kind: 'key', key: 'Backspace' });
    await host.input({ kind: 'paste', text: '-pasted' });
    assert.equal(await value(), 'a1@-pasted');
    await host.input({ kind: 'key', key: 'Meta+a' });
    await host.input({ kind: 'type', text: 'z' });
    assert.equal(await value(), 'z', 'select all, then replace');
    await host.input({ kind: 'key', key: 'Meta+q' });

    await host.input({ kind: 'wheel', x: 0.5, y: 0.5, dx: 0, dy: 400 });
    await until('scrolled', async () => await host.page.evaluate(() => scrollY) > 0);
    await host.input({ kind: 'wheel', x: 0.5, y: 0.5, dx: 0, dy: -400 });
    await until('scrolled back', async () => await host.page.evaluate(() => scrollY) === 0);

    await click(150, 220);
    await until('showed the popup', () => frames.at(-1).url === `${base}/popup`);
    await click(50, 20);
    await until('came back from the popup', () => frames.at(-1).url === `${base}/`);
    assert.equal(await value(), 'z', 'the page is as they left it');

    await host.steer({ on: false });
    await host.input({ kind: 'type', text: 'x' });
    assert.equal(await value(), 'z', 'nothing gets in after it is handed back');
  });

// AURA_EXTENSION_BROWSER runs this one in another browser, such as Brave, which reads its native
// messaging manifest from Google Chrome's folder and so has one written there.
const extensionBrowser = process.env.AURA_EXTENSION_BROWSER;
const extensionHostDirs = extensionBrowser
  ? [join(process.env.HOME, 'Library/Application Support/Google/Chrome/NativeMessagingHosts')] : [];

test('through the extension: a normal browser that does not say it is automated, with no port open',
  { skip: !available, timeout: 120000 }, async t => {
    const previousCwd = process.cwd(), directory = await mkdtemp(join(tmpdir(), 'aura-browser-host-extension-'));
    const at = 'position:absolute;width:200px;height:40px';
    const site = createServer((request, response) => {
      if (request.url === '/set') response.setHeader('Set-Cookie', ['session=kept-over-restarts; Max-Age=600', 'short=until-quit']);
      response.setHeader('Content-Type', 'text/html');
      response.end(request.url === '/popup'
        ? `<body style="margin:0"><button style="${at};left:0;top:0" onclick="window.close()">Done</button></body>`
        : `<body style="margin:0;height:3000px"><input id="code" style="${at};left:100px;top:100px">
          <button style="${at};left:100px;top:200px" onclick="window.open('/popup')">Sign in with</button></body>`);
    });
    const base = await listen(site);
    const away = createServer((request, response) => response.end('elsewhere'));
    const elsewhere = await listen(away);
    const frames = [], events = [];
    const launch = async (extra = {}) => {
      const host = new BrowserHost(event => (event.event === 'frame' ? frames : events).push(event));
      await host.launch({ executablePath: extensionBrowser ?? chrome, profileDir: join(directory, 'profile'), startURL: `${base}/`,
        allowedOrigins: [base], window: { width: 1280, height: 720 }, scale: 1,
        extension: { directory: join(previousCwd, 'Sources/Aura/Resources/extension'),
          script: join(previousCwd, 'Sources/Aura/Resources/aura-native-host.mjs'), bridgeDir: join(directory, 'bridge'),
          hostDirs: extensionHostDirs },
        ...extra });
      await host.perform({ action: 'goto', url: `${base}/` }, pacing);
      return host;
    };
    const hosts = [];
    t.after(async () => {
      for (const host of hosts) await host.close().catch(() => {});
      for (const server of [site, away]) { server.closeAllConnections(); await new Promise(resolve => server.close(resolve)); }
      process.chdir(previousCwd);
      await rm(directory, { recursive: true, force: true }).catch(() => {});
    });
    process.chdir(engine);
    const until = async (what, check) => {
      for (let i = 0; i < 250; i++) { if (await check()) return; await new Promise(resolve => setTimeout(resolve, 20)); }
      assert.fail(`never ${what}`);
    };
    const click = css => ({ action: 'click', target: { candidates: [{ css }] } });

    let host = await launch(); hosts.push(host);
    // Chrome for Testing all but stops drawing while the Mac's screen is locked, and clicks wait on frames.
    const drawn = await host.page.evaluate(() => new Promise(resolve => {
      let frames = 0;
      (function count() { frames++; requestAnimationFrame(count); })();
      setTimeout(() => resolve(frames), 1000);
    }));
    if (drawn < 10) return t.skip('the browser is not drawing; unlock the screen');
    assert.equal(await host.page.evaluate(() => navigator.webdriver), false);
    assert.deepEqual(await host.page.evaluate(() => [innerWidth, innerHeight]), [1280, 720]);
    const listening = () => {
      try { return execFileSync('/usr/sbin/lsof', ['-nP', '-a', '-p', String(host.chromePid), '-iTCP', '-sTCP:LISTEN'], { encoding: 'utf8' }); }
      catch { return ''; }
    };
    assert.equal(listening(), '', 'nothing to connect to');

    await host.perform({ action: 'fill', target: { candidates: [{ css: '#code' }] }, value: { literal: 'typed' } }, pacing);
    assert.equal(await host.page.locator('#code').inputValue(), 'typed');
    assert.ok((await host.inspect()).elements.some(e => e.name === 'Sign in with'));
    assert.ok((await host.screenshot()).jpeg.length > 1000);

    await host.perform(click('button'), pacing);
    await until('worked in the popup', () => host.page.url() === `${base}/popup`);
    await host.perform(click('button'), pacing);
    await until('came back from the popup', () => host.page.url() === `${base}/`);

    await assert.rejects(host.perform({ action: 'goto', url: `${elsewhere}/` }, pacing), /originRefused/);
    await host.page.evaluate(url => { location.href = url; }, `${elsewhere}/`);
    await until('refused the way out', () => events.some(e => e.event === 'navigationRefused' && e.url === `${elsewhere}/`));
    await new Promise(resolve => setTimeout(resolve, 500));
    await host.perform({ action: 'goto', url: `${base}/` }, pacing);

    await host.steer({ on: true });
    await until('sent a picture', () => frames.length > 0);
    for (const kind of ['down', 'up']) await host.input({ kind, x: 150 / 1280, y: 120 / 720, button: 'left', clicks: 1 });
    for (const character of 'a@€') await host.input({ kind: 'type', text: character });
    assert.equal(await host.page.locator('#code').inputValue(), 'a@€');
    await host.steer({ on: false });

    await host.perform({ action: 'goto', url: `${base}/set` }, pacing);
    await host.close();
    host = await launch(); hosts.push(host);
    assert.match(await host.page.evaluate(() => document.cookie), /session=kept-over-restarts/, 'signed in still');
    assert.deepEqual(await host.clearSession(), {});
    assert.equal(await host.page.evaluate(() => document.cookie), '');
    await host.close();

    host = await launch({ scale: 2, window: { width: 1280, height: 720 } }); hosts.push(host);
    const take = join(directory, 'frames');
    await mkdir(take);
    await host.startFrames({ dir: take });
    await host.page.evaluate(() => { let n = 0; setInterval(() => { document.body.style.background = ++n % 2 ? '#fff' : '#eee'; }, 50); });
    const latest = async () => {
      const name = (await readdir(take)).filter(name => name.endsWith('.jpg')).sort().at(-1);
      if (!name) return null;
      const picture = await readFile(join(take, name));
      for (let i = 2; i < picture.length;) {
        const marker = picture[i + 1];
        if (marker >= 0xc0 && marker <= 0xc3) return [picture.readUInt16BE(i + 7), picture.readUInt16BE(i + 5)];
        i += 2 + picture.readUInt16BE(i + 2);
      }
      return null;
    };
    // The first frames can be a few pixels short while the window is still settling.
    await until('filmed at the full size', async () => String(await latest()) === '2560,1440');
  });

test('drop-down lists and file pickers are put to the person, never opened in the browser',
  { skip: !available, timeout: 60000 }, async t => {
    const previousCwd = process.cwd(), directory = await mkdtemp(join(tmpdir(), 'aura-browser-host-lists-'));
    const site = createServer((request, response) => {
      response.setHeader('Content-Type', 'text/html');
      response.end(`<body style="margin:0"><select id="s" style="position:absolute;left:100px;top:100px;width:200px;height:40px"
        onchange="document.title=this.value"><option value="a">Alpha</option><option value="b">Beta</option></select>
        <input type="file" id="f" style="position:absolute;left:100px;top:200px;width:300px;height:40px"
        onchange="this.files[0].text().then(text => document.title = this.files[0].name + ':' + text)">`);
    });
    const base = await listen(site);
    const events = [];
    const host = new BrowserHost(event => events.push(event));
    t.after(async () => {
      await host.close().catch(() => {});
      site.closeAllConnections(); await new Promise(resolve => site.close(resolve));
      process.chdir(previousCwd);
      await rm(directory, { recursive: true, force: true });
    });
    const note = join(directory, 'note.txt');
    await writeFile(note, 'hello');
    process.chdir(engine);
    await host.launch({ executablePath: chrome, profileDir: join(directory, 'profile'), startURL: `${base}/`,
      allowedOrigins: [base], window: { width: 1000, height: 600 }, scale: 1 });
    await host.perform({ action: 'goto', url: `${base}/` }, pacing);
    const until = async (what, check) => {
      for (let i = 0; i < 250; i++) { if (await check()) return; await new Promise(resolve => setTimeout(resolve, 20)); }
      assert.fail(`never ${what}`);
    };
    const click = async (x, y) => {
      for (const kind of ['down', 'up']) await host.input({ kind, x: x / 1000, y: y / 600, button: 'left', clicks: 1 });
    };
    await host.steer({ on: true });
    await until('sent a picture', () => events.some(e => e.event === 'frame'));

    await click(150, 120);
    const list = events.find(e => e.event === 'choose');
    assert.deepEqual([list.options, list.selected], [['Alpha', 'Beta'], 0]);
    await host.input({ kind: 'choose', index: 1 });
    await until('chose', async () => await host.page.title() === 'b');

    await click(150, 220);
    await until('asked for a file', () => events.some(e => e.event === 'files'));
    assert.equal(events.find(e => e.event === 'files').multiple, false);
    await host.input({ kind: 'files', paths: [note] });
    await until('read the file', async () => await host.page.title() === 'note.txt:hello');
  });

test('types a one-time code into one box or a row of them, and only on the host asked about',
  { skip: !available, timeout: 60000 }, async t => {
    const previousCwd = process.cwd(), directory = await mkdtemp(join(tmpdir(), 'aura-browser-host-code-'));
    const site = createServer((request, response) => {
      response.setHeader('Content-Type', 'text/html');
      response.end(request.url === '/boxes'
        ? `<div id="row">${'<input maxlength="1" style="width:30px">'.repeat(6)}</div><script>
            const boxes = [...document.querySelectorAll('input')];
            boxes.forEach((box, i) => box.addEventListener('input', () => {
              boxes[i + 1]?.focus();
              document.title = boxes.map(b => b.value).join('');
            }));</script>`
        : request.url === '/plain' ? '<input placeholder="Search"><input name="postcode">'
        : `<form onsubmit="event.preventDefault(); document.title = 'sent ' + c.value">
            <label>Verification code <input id="c"></label><button>Verify</button></form>`);
    });
    const base = await listen(site);
    const host = new BrowserHost();
    t.after(async () => {
      await host.close().catch(() => {});
      site.closeAllConnections(); await new Promise(resolve => site.close(resolve));
      process.chdir(previousCwd);
      await rm(directory, { recursive: true, force: true });
    });
    process.chdir(engine);
    await host.launch({ executablePath: chrome, profileDir: join(directory, 'profile'), startURL: `${base}/`,
      allowedOrigins: [base], window: { width: 1000, height: 600 }, scale: 1 });
    const open = path => host.perform({ action: 'goto', url: `${base}${path}` }, pacing);
    const at = new URL(base).host;

    await open('/');
    assert.deepEqual(await host.codeForm(), { host: at, label: 'Verification code' });
    await assert.rejects(host.enterCode({ code: '123456', host: 'evil.test' }), /signInHostChanged/);
    assert.equal(await host.page.locator('#c').inputValue(), '', 'nothing typed on the wrong host');
    await host.enterCode({ code: '123 456', host: at });
    assert.equal(await host.page.title(), 'sent 123456');

    await open('/boxes');
    assert.deepEqual(await host.codeForm(), { host: at, label: 'Code' });
    await host.enterCode({ code: '482913', host: at });
    assert.equal(await host.page.title(), '482913');

    await open('/plain');
    assert.deepEqual(await host.codeForm(), {});
  });
