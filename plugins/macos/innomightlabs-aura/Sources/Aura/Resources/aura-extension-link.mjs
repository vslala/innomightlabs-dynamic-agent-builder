// Drives a normally started browser through Aura's extension, with no debugging port: the extension
// reaches a native host, which reaches this process over a Unix socket. `ExtensionTransport` then
// stands in for a DevTools connection, so Playwright works as it does with its own browser.
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { chmod, mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { createServer } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

export const NATIVE_HOST = 'com.innomightlabs.aura.browser';
// From the public key in the extension's manifest, so it is the same wherever it is loaded from.
export const EXTENSION_ID = 'ddlnjlbonoolfegmcoikdmgkdoejmmam';
// The browser takes at most 1 MB at once from a native host.
const PART = 256 * 1024;

const quoted = path => `'${path.replaceAll("'", `'\\''`)}'`;

/** Tells the browser how to start Aura's native host: one launcher script and a manifest naming it. */
export async function registerNativeHost({ bridgeDir, hostDirs, script, node = process.execPath }) {
  await mkdir(bridgeDir, { recursive: true, mode: 0o700 });
  const launcher = join(bridgeDir, 'aura-native-host');
  await writeFile(launcher, `#!/bin/sh\nexec ${quoted(node)} ${quoted(script)}\n`);
  await chmod(launcher, 0o700);
  const manifest = JSON.stringify({ name: NATIVE_HOST, description: 'Aura', path: launcher, type: 'stdio',
    allowed_origins: [`chrome-extension://${EXTENSION_ID}/`] });
  for (const dir of hostDirs) {
    await mkdir(dir, { recursive: true });
    await writeFile(join(dir, `${NATIVE_HOST}.json`), manifest);
  }
}

/** Starts the browser and waits for its extension to connect. Nothing else can connect afterwards. */
export async function startBrowser({ executable, args, timeout = 20000 }) {
  const folder = await mkdtemp(join(tmpdir(), 'aura-')), path = join(folder, 's');
  const server = createServer();
  server.listen(path);
  await once(server, 'listening');
  const child = spawn(executable, args, { stdio: 'ignore', env: { ...process.env, AURA_BROWSER_SOCKET: path } });
  let timer;
  try {
    const socket = await Promise.race([
      once(server, 'connection').then(([socket]) => socket),
      once(child, 'exit').then(() => { throw new Error('browserExited'); }),
      new Promise((_, reject) => { timer = setTimeout(() => reject(new Error('extensionNotLoaded')), timeout); }),
    ]);
    return { child, socket };
  } catch (error) {
    child.kill('SIGKILL');
    throw error;
  } finally {
    clearTimeout(timer);
    server.close();
    await rm(folder, { recursive: true, force: true });
  }
}

/**
 * Asks the browser to quit and waits for it. An interrupt, not a terminate: Brave ends on the latter
 * without writing what was last signed into.
 */
export async function stopBrowser(child, timeout = 4000) {
  if (child.exitCode !== null || child.signalCode !== null) return;
  const exited = once(child, 'exit');
  child.kill('SIGINT');
  const timer = setTimeout(() => child.kill('SIGKILL'), timeout);
  await exited;
  clearTimeout(timer);
}

/**
 * Playwright's connection to the browser. What concerns the browser as a whole is answered here,
 * since an extension has no such connection; everything else goes to the tab it names.
 *
 * A tab has one real debugging session, shared by every session Playwright opens on it. So screencast
 * frames and paused requests go only to the session that asked for them.
 */
export class ExtensionTransport {
  constructor(socket) {
    this.socket = socket;
    this.nextAsk = 0; this.nextSession = 0;
    this.asked = new Map();
    this.tabs = new Map();     // tab id → { sessionId, targetInfo, fetch, screencast }
    this.sessions = new Map(); // session id → { tabId, extra, domains }
    this.children = new Map(); // a frame's own session id → tab id
    this.browserSessions = new Set(); // sessions on the browser as a whole, which are answered here
    this.buffer = [];
    this.size = 0;
    socket.on('data', chunk => this.receive(chunk));
    socket.on('close', () => this.ended());
    socket.on('error', () => this.ended());
  }

  /**
   * Opens the window Aura works in, at `left` and `top`, to hold a `page` of that size.
   * Returns the room it has for one, which is less where the screen is too small.
   */
  async open(bounds) {
    const tab = await new Promise((resolve, reject) =>
      this.ask('Aura.open', bounds, undefined, undefined, (error, result) => (error ? reject(new Error(error)) : resolve(result))));
    this.userAgent = tab.userAgent;
    this.addTab(tab);
    return tab.room;
  }

  addTab({ tabId, targetInfo }) {
    const sessionId = `aura-tab-${++this.nextSession}`;
    this.tabs.set(tabId, { sessionId, targetInfo: { ...targetInfo, attached: true } });
    this.sessions.set(sessionId, { tabId, extra: false, domains: new Set() });
  }

  /** `done` is called as the answer arrives, so it keeps its place among the events around it. */
  ask(method, params, tabId, sessionId, done) {
    const id = ++this.nextAsk;
    this.asked.set(id, done);
    this.write(JSON.stringify({ id, method, params, tabId, sessionId }));
  }

  write(text) {
    const frame = value => {
      const body = Buffer.from(JSON.stringify(value)), length = Buffer.alloc(4);
      length.writeUInt32LE(body.length);
      this.socket.write(Buffer.concat([length, body]));
    };
    if (text.length <= PART) return frame(JSON.parse(text));
    for (let at = 0; at < text.length; at += PART) {
      frame({ part: text.slice(at, at + PART), last: at + PART >= text.length });
    }
  }

  receive(chunk) {
    this.buffer.push(chunk);
    this.size += chunk.length;
    // Joined only once a whole message is in, so a large one is not copied over and over.
    while (this.size >= 4) {
      if (this.buffer[0].length < 4) this.buffer = [Buffer.concat(this.buffer)];
      const length = this.buffer[0].readUInt32LE(0);
      if (this.size < 4 + length) return;
      const all = Buffer.concat(this.buffer);
      this.buffer = [all.subarray(4 + length)];
      this.size -= 4 + length;
      this.handle(JSON.parse(all.subarray(4, 4 + length)));
    }
  }

  handle(message) {
    if (message.event === undefined) {
      const done = this.asked.get(message.id);
      this.asked.delete(message.id);
      done?.(message.error, message.result);
    } else if (message.event === 'cdp') this.fromTab(message);
    else if (message.event === 'popup') {
      const opener = this.tabs.get(message.openerTabId);
      this.addTab({ tabId: message.tabId, targetInfo: { ...message.targetInfo, openerId: opener?.targetInfo.targetId } });
      this.announce(message.tabId);
    } else if (message.event === 'tabClosed') this.removeTab(message.tabId);
    else if (message.event === 'stopped') this.close();
  }

  announce(tabId) {
    const { sessionId, targetInfo } = this.tabs.get(tabId);
    this.emit({ method: 'Target.attachedToTarget', params: { sessionId, targetInfo, waitingForDebugger: false } });
  }

  removeTab(tabId) {
    const tab = this.tabs.get(tabId);
    if (!tab) return;
    this.tabs.delete(tabId);
    for (const [id, session] of this.sessions) if (session.tabId === tabId) this.sessions.delete(id);
    for (const [id, owner] of this.children) if (owner === tabId) this.children.delete(id);
    this.emit({ method: 'Target.detachedFromTarget', params: { sessionId: tab.sessionId, targetId: tab.targetInfo.targetId } });
  }

  fromTab({ tabId, sessionId, method, params }) {
    const tab = this.tabs.get(tabId);
    if (!tab) return;
    if (method === 'Target.attachedToTarget') this.children.set(params.sessionId, tabId);
    if (sessionId) return this.emit({ method, params, sessionId });
    const domain = method.split('.')[0];
    if (domain === 'Fetch') return this.emit({ method, params, sessionId: tab.fetch ?? tab.sessionId });
    if (method === 'Page.screencastFrame') return this.emit({ method, params, sessionId: tab.screencast });
    this.emit({ method, params, sessionId: tab.sessionId });
    for (const [id, session] of this.sessions) {
      if (session.extra && session.tabId === tabId && session.domains.has(domain)) this.emit({ method, params, sessionId: id });
    }
  }

  // What Playwright calls: one DevTools message.
  send({ id, method, params, sessionId }) {
    const reply = (error, result) => this.emit(error === undefined
      ? { id, sessionId, result } : { id, sessionId, error: { code: -32000, message: error } });
    try {
      if (sessionId && !this.browserSessions.has(sessionId)) this.toTab(method, params, sessionId, reply);
      else reply(undefined, this.toBrowser(method, params, sessionId));
    } catch (error) { reply(error.message); }
  }

  toBrowser(method, params, from) {
    switch (method) {
      case 'Browser.getVersion': {
        const product = /Chrome\/[\d.]+/.exec(this.userAgent)?.[0] ?? 'Chrome/130.0.0.0';
        return { protocolVersion: '1.3', product, revision: '', userAgent: this.userAgent, jsVersion: '' };
      }
      case 'Target.setAutoAttach':
        if (params.autoAttach) for (const tabId of this.tabs.keys()) this.announce(tabId);
        return {};
      case 'Target.getTargetInfo':
        return { targetInfo: { targetId: 'aura-browser', type: 'browser', title: '', url: '', attached: true } };
      case 'Target.attachToBrowserTarget': {
        const sessionId = `aura-browser-${++this.nextSession}`;
        this.browserSessions.add(sessionId);
        return { sessionId };
      }
      case 'Target.attachToTarget': {
        const [tabId, tab] = [...this.tabs].find(([, tab]) => tab.targetInfo.targetId === params.targetId) ?? [];
        if (!tab) throw new Error('No target with given id found');
        const sessionId = `aura-extra-${++this.nextSession}`;
        this.sessions.set(sessionId, { tabId, extra: true, domains: new Set(), parent: from });
        return { sessionId };
      }
      case 'Target.detachFromTarget': {
        const parent = this.sessions.get(params.sessionId)?.parent ?? from;
        this.sessions.delete(params.sessionId);
        this.emit({ method: 'Target.detachedFromTarget', params: { sessionId: params.sessionId }, sessionId: parent });
        return {};
      }
      case 'Browser.setDownloadBehavior': case 'Target.setDiscoverTargets': return {};
      default: throw new Error(`'${method}' wasn't found`);
    }
  }

  toTab(method, params, sessionId, reply) {
    const session = this.sessions.get(sessionId);
    const tabId = session?.tabId ?? this.children.get(sessionId);
    if (tabId === undefined) throw new Error('Session with given id not found');
    // The window is Aura's to place, and an extension cannot reach the Browser domain anyway.
    if (method.startsWith('Browser.')) return reply(undefined, method === 'Browser.getWindowForTarget' ? { windowId: 1, bounds: {} } : {});
    if (session) {
      const [domain, name] = method.split('.'), tab = this.tabs.get(tabId);
      if (name === 'enable') session.domains.add(domain);
      if (method === 'Fetch.enable') tab.fetch = sessionId;
      if (method === 'Page.startScreencast') tab.screencast = sessionId;
      // Letting go of one session must not let go of what the others share.
      if (session.extra && name === 'disable') { session.domains.delete(domain); return reply(undefined, {}); }
    }
    this.ask(method, params, tabId, session ? undefined : sessionId, reply);
  }

  // One message a turn, as from a socket: whatever one leads to happens before the next is seen.
  emit(message) { setImmediate(() => this.onmessage?.(message)); }

  close() { this.socket.destroy(); }

  ended() {
    for (const done of this.asked.values()) done('Target closed');
    this.asked.clear();
    const onclose = this.onclose;
    this.onclose = undefined;
    onclose?.();
  }
}
