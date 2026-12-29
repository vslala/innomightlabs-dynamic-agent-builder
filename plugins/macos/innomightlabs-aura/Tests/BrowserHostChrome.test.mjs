import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { once, EventEmitter } from 'node:events';
import { mkdtemp, rm, access, mkdir, writeFile } from 'node:fs/promises';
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

test('real pinned engine: blank launch, redirect-hop prevention, subframes, credential labels and recoverable handover',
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
      else if (request.url === '/handover-start') { response.writeHead(302, { Location: `${other}/manual` }); response.end(); }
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
      allowedOrigins: [base], window: { width: 1280, height: 800 }, capture: false });
    assert.ok(session.chromePid > 0);
    const commandLine = execFileSync('/bin/ps', ['-p', String(session.chromePid), '-o', 'args='], { encoding: 'utf8' });
    assert.match(commandLine, /(?:^|\s)--hide-crash-restore-bubble(?:\s|$)/);
    assert.equal(host.page.url(), 'about:blank');
    assert.equal(startRequests, 0, 'launch must not visit startURL');
    const calibration = await host.calibration();
    assert.ok(calibration.viewport.width > 0);
    const image = await host.page.screenshot();
    assert.deepEqual([...image.subarray(0, 8)], [137, 80, 78, 71, 13, 10, 26, 10]);

    await assert.rejects(host.navigateForHandover(`${base}/start`), { code: 'userControlRequired' });
    await host.setUserControl(true);
    await host.navigateForHandover(`${base}/start`);
    assert.equal(startRequests, 1); assert.equal(host.calibrating, false);
    await assert.rejects(host.perform({ action: 'wait', seconds: 0 }, pacing), { code: 'userControl' });
    await assert.rejects(host.navigateForHandover(`${other}/disallowed-initial`), { code: 'originRefused' });
    assert.equal(requests.includes('/disallowed-initial'), false);
    const handoverEventCount = events.length;
    await host.navigateForHandover(`${base}/handover-start`);
    assert.equal(host.page.url(), `${other}/manual`);
    assert.equal(events.length, handoverEventCount, 'handover navigation must not publish page events');
    await assert.rejects(host.setUserControl(false), { code: 'notReady' });
    assert.equal(host.userControl, true);
    await host.navigateForHandover(`${base}/start`);
    await host.setUserControl(false);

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
    assert.ok(requests.includes('/frame'), 'HTTP(S) subframes must load even outside handover');
    await host.perform({ action: 'goto', url: `${base}/start` }, pacing);
    const target = { candidates: [{ css: '#f1' }] };
    await assert.rejects(host.perform({ action: 'fill', target, value: { literal: 'non-secret-test-value' } }, pacing), { code: 'sensitiveInput' });
    await host.page.locator('#f1').focus();
    await assert.rejects(host.perform({ action: 'press', key: 'Enter' }, pacing), { code: 'sensitiveInput' });
    assert.equal(await host.page.locator('#f1').inputValue(), '');

    await host.setUserControl(true);
    const handoverFrameLoaded = new Promise(resolve => external.on('request', request => { if (request.url === '/frame') resolve(); }));
    await host.navigateForHandover(`${base}/frames`);
    await handoverFrameLoaded;
    await host.page.goto(`${other}/manual`);
    const popupCreated = host.context.waitForEvent('page');
    await host.page.evaluate(url => window.open(url), `${other}/popup`);
    const popup = await popupCreated;
    await popup.waitForLoadState('domcontentloaded');
    await assert.rejects(host.setUserControl(false), { code: 'notReady' });
    assert.equal(host.userControl, true); assert.equal(popup.isClosed(), false); assert.equal(host.page.isClosed(), false);
    await host.page.goto(`${base}/start`);
    await host.setUserControl(false);
    assert.equal(popup.isClosed(), true);
    assert.ok((await host.metrics()).width > 0);

    const deniedPopup = host.context.waitForEvent('page');
    await host.page.evaluate(url => window.open(url), `${other}/popup-denied`);
    const denied = await deniedPopup;
    if (!denied.isClosed()) await denied.waitForEvent('close');
    assert.equal(requests.includes('/popup-denied'), false, 'a refused popup must not issue a document request');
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
