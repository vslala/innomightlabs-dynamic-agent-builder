import { createInterface } from 'node:readline';
import { execFileSync } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { appendFile, mkdir, readFile, writeFile } from 'node:fs/promises';
import { renameSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join, resolve } from 'node:path';
import { ExtensionTransport, registerNativeHost, startBrowser, stopBrowser } from './aura-extension-link.mjs';


export const MAX_LINE = 2 * 1024 * 1024;
// The pages an agent writes, served from the project's folder under a name no network resolves.
export const PAGES_ORIGIN = 'https://pages.aura.invalid';
const PAGE_TYPES = { html: 'text/html; charset=utf-8', css: 'text/css; charset=utf-8', js: 'text/javascript; charset=utf-8',
  json: 'application/json', svg: 'image/svg+xml', png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg',
  gif: 'image/gif', webp: 'image/webp', woff2: 'font/woff2', mp4: 'video/mp4', vrm: 'model/gltf-binary' };
// The renderer of animated scenes, a folder beside this script.
const RENDERER = 'aura/stage/';
const RENDERER_FILE = /^(?:[A-Za-z0-9_-][A-Za-z0-9_.-]*\/){0,4}[A-Za-z0-9_-][A-Za-z0-9_.-]*$/;
const STAGE_FILES = { 'aura/stage.js': 'aura-stage.js', 'aura/mermaid.min.js': 'mermaid.min.js', 'aura/rough.js': 'rough.js' };
const partNames = names => Array.isArray(names) && names.length <= 200 && names.every(n => typeof n === 'string' && n.length <= 200);
const isPage = url => { try { return new URL(url).origin === PAGES_ORIGIN; } catch { return false; } };
const fail = code => { throw new HostError(code); };
export class HostError extends Error { constructor(code) { super(code); this.code = code; } }
const bounded = (n, min, max) => Number.isFinite(n) && n >= min && n <= max;
const text = (s, max = 2048) => typeof s === 'string' && s.length > 0 && Buffer.byteLength(s) <= max;
export function origin(raw) {
  if (!text(raw, 8192)) fail('invalidURL');
  let url;
  try { url = new URL(raw); } catch { fail('invalidURL'); }
  if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password) fail('invalidURL');
  return url.origin;
}
const absolute = path => text(path, 8192) && path.startsWith('/');
function validExtension({ directory, script, bridgeDir, hostDirs, window }) {
  return [directory, script, bridgeDir].every(absolute) && Array.isArray(hostDirs) && hostDirs.length <= 8 && hostDirs.every(absolute) &&
    (window == null || ['left', 'top'].every(key => Number.isInteger(window[key]) && bounded(window[key], -20000, 20000)));
}
export function validateLaunch(c) {
  if (!text(c.profileDir, 8192) || !c.profileDir.startsWith('/') || !c.window ||
      !text(c.executablePath, 8192) || !c.executablePath.startsWith('/') ||
      !Number.isInteger(c.window.width) || !bounded(c.window.width, 320, 7680) ||
      !Number.isInteger(c.window.height) || !bounded(c.window.height, 240, 4320) ||
      !Array.isArray(c.allowedOrigins) || !bounded(c.allowedOrigins.length, 1, 64) ||
      (c.scale != null && !bounded(c.scale, 1, 4))) fail('invalidLaunch');
  if (c.extension != null && !validExtension(c.extension)) fail('invalidLaunch');
  const allowed = c.allowedOrigins.map(raw => {
    if (!text(raw)) fail('invalidOrigin');
    const result = origin(raw), u = new URL(raw);
    if (!['', '/'].includes(u.pathname) || u.search || u.hash) fail('invalidOrigin');
    return result;
  });
  if (new Set(allowed).size !== allowed.length || !allowed.includes(origin(c.startURL))) fail('invalidOrigin');
  return new Set(allowed);
}
// A page keeps to the allowed sites; what it frames may come from anywhere on the web.
export function navigationAllowed(url, allowed, subframe = false) {
  try { return subframe ? !!origin(url) : allowed.has(origin(url)); } catch { return false; }
}
export function validateCandidate(c) {
  if (!c || typeof c !== 'object' || Object.keys(c).some(k => !['testId', 'role', 'name', 'text', 'css'].includes(k))) fail('invalidLocator');
  const kinds = ['testId', 'role', 'text', 'css'].filter(k => c[k] !== undefined);
  if (kinds.length !== 1 || !text(c[kinds[0]]) || (c.role === undefined ? c.name !== undefined : !text(c.name))) fail('invalidLocator');
  if (c.css && /iframe|frame|>>>/i.test(c.css)) fail('framesUnsupported');
  return kinds[0];
}
export function validatePacing(p) {
  if (!p || !bounded(p.moveSeconds, 0, 5) || !Number.isInteger(p.steps) || !bounded(p.steps, 1, 240) ||
      !Number.isInteger(p.typeDelayMs) || !bounded(p.typeDelayMs, 0, 200)) fail('invalidPacing');
}
export function sensitiveInput(info) {
  const type = (info.type ?? '').toLowerCase();
  const autocomplete = (info.autocomplete ?? '').toLowerCase();
  const identity = [info.name, info.id, info.label, info.placeholder].filter(Boolean).join(' ');
  return ['password', 'email', 'hidden', 'file'].includes(type) ||
    /(?:password|username|email|one-time-code|cc-|webauthn)/i.test(autocomplete) ||
    /(?:pass(?:word|code)?|secret|token|api.?key|credential|log.?in|sign.?in|user.?name|e.?mail|otp|verification.?code|credit.?card)/i.test(identity);
}
export function inputIdentity(el) {
  const labelText = node => {
    if (!node || node === el || node.isContentEditable || node.matches?.('input,textarea,[contenteditable]')) return '';
    const copy = node.cloneNode(true);
    for (const field of copy.querySelectorAll('input,textarea,[contenteditable]')) field.remove();
    return copy.textContent;
  };
  const referencedLabels = (el.getAttribute('aria-labelledby') ?? '').split(/\s+/)
    .filter(Boolean).map(id => labelText(el.ownerDocument.getElementById(id)));
  const clean = value => (value ?? '').replace(/\s+/g, ' ').trim();
  const ariaLabel = el.getAttribute('aria-label');
  const associatedLabels = [...new Set([...(el.labels ?? []), el.closest?.('label')].filter(Boolean))].map(labelText);
  return { type: el.getAttribute('type'), autocomplete: el.getAttribute('autocomplete'),
    name: el.getAttribute('name'), id: el.id,
    // Security examines every source, even those overridden in the accessible name.
    label: [ariaLabel, ...associatedLabels, ...referencedLabels].filter(Boolean).join(' '),
    accessibleName: clean(referencedLabels.join(' ')) || clean(ariaLabel) || clean(associatedLabels.join(' ')),
    placeholder: el.getAttribute('placeholder') ?? el.getAttribute('aria-placeholder') };
}

// Fetch pauses every document request before network dispatch, including redirect successors.
// Playwright routing alone only sees the first request of a redirect chain in 1.52.
export async function installDocumentGuard(session, { allowed, refused, failed }) {
  await session.send('Page.enable');
  const tree = (await session.send('Page.getFrameTree')).frameTree;
  let mainFrameID = tree.frame.id;
  const subframes = new Set();
  const rememberChildren = node => {
    for (const child of node.childFrames ?? []) { subframes.add(child.frame.id); rememberChildren(child); }
  };
  rememberChildren(tree);
  session.on('Page.frameAttached', ({ frameId }) => subframes.add(frameId));
  session.on('Page.frameDetached', ({ frameId }) => subframes.delete(frameId));
  session.on('Page.frameNavigated', ({ frame }) => {
    if (!frame.parentId) { mainFrameID = frame.id; subframes.delete(frame.id); }
    else subframes.add(frame.id);
  });
  session.on('Fetch.requestPaused', event => {
    void (async () => {
      // Unknown frame identities fail closed as top-level documents, not unrestricted subframes.
      const main = event.frameId === mainFrameID || !subframes.has(event.frameId);
      if (allowed(event.request.url, main)) {
        await session.send('Fetch.continueRequest', { requestId: event.requestId });
      } else {
        await session.send('Fetch.failRequest', { requestId: event.requestId, errorReason: 'BlockedByClient' });
        if (main) refused(event.request.url);
      }
    })().catch(failed);
  });
  await session.send('Fetch.enable', { patterns: [{ urlPattern: '*', resourceType: 'Document', requestStage: 'Request' }] });
}



// What the agent sees of a page: the things on it that can be used, each with a target that was
// checked to find exactly that element, plus enough text to know where it is. Field values are
// never read. Self-contained: it is sent to the page as text.
export function inspectPage(inputIdentity, limit) {
  const INTERACTIVE = '[contenteditable]:not([contenteditable=false]),button,a[href],input,select,textarea,summary,[role=button],[role=link],[role=tab],[role=menuitem],[role=checkbox],[role=switch],[role=option],[onclick]';
  const TEXT_FIELD = el => el.isContentEditable || el.tagName === 'TEXTAREA' || (el.tagName === 'INPUT' &&
    !['checkbox', 'radio', 'button', 'submit', 'reset', 'image', 'file', 'range', 'color'].includes((el.getAttribute('type') || 'text').toLowerCase()));
  const clean = s => (s ?? '').replace(/\s+/g, ' ').trim();
  const visible = el => {
    const r = el.getBoundingClientRect(), s = getComputedStyle(el);
    return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none';
  };
  const roleOf = el => {
    const explicit = clean(el.getAttribute('role')).split(' ')[0];
    if (explicit) return explicit;
    const tag = el.tagName.toLowerCase(), type = (el.getAttribute('type') || '').toLowerCase();
    if (tag === 'button' || tag === 'summary') return 'button';
    if (tag === 'a' && el.hasAttribute('href')) return 'link';
    if (tag === 'select') return 'combobox';
    if (tag === 'textarea' || el.isContentEditable) return 'textbox';
    if (/^h[1-6]$/.test(tag)) return 'heading';
    if (tag === 'input') {
      if (type === 'checkbox' || type === 'radio') return type;
      return ['button', 'submit', 'reset', 'image'].includes(type) ? 'button' : 'textbox';
    }
    return '';
  };
  const contentText = el => {
    if (!el.querySelector('input,textarea,[contenteditable]')) return clean(el.innerText);
    const copy = el.cloneNode(true);
    for (const field of copy.querySelectorAll('input,textarea,[contenteditable]')) field.remove();
    return clean(copy.textContent);
  };
  const nameOf = el => {
    const identity = inputIdentity(el);
    if (identity.accessibleName) return identity.accessibleName;
    // An editor's contents are its value, never a stable accessible name or locator.
    if (TEXT_FIELD(el)) return clean(el.getAttribute('title')) || clean(identity.placeholder);
    if (el.tagName === 'INPUT' && ['button', 'submit', 'reset'].includes((el.getAttribute('type') || '').toLowerCase())) return clean(el.value);
    return contentText(el) || clean(el.getAttribute('alt')) || clean(el.getAttribute('title')) || clean(el.getAttribute('placeholder'));
  };
  const cssPath = el => {
    const parts = [];
    for (let node = el, depth = 0; node && node.nodeType === 1 && depth < 6; node = node.parentElement, depth++) {
      if (node.id && document.querySelectorAll(`#${CSS.escape(node.id)}`).length === 1) { parts.unshift(`#${CSS.escape(node.id)}`); break; }
      const tag = node.tagName.toLowerCase();
      const same = node.parentElement ? [...node.parentElement.children].filter(c => c.tagName === node.tagName) : [node];
      parts.unshift(same.length > 1 ? `${tag}:nth-of-type(${same.indexOf(node) + 1})` : tag);
      if (node === document.body) break;
    }
    return parts.join(' > ');
  };
  const named = [...document.querySelectorAll(INTERACTIVE + ',[role],h1,h2,h3,h4,h5,h6')].filter(visible)
    .map(el => [roleOf(el), nameOf(el)]);
  const target = el => {
    const attr = ['data-testid', 'data-test', 'data-qa'].find(a => el.getAttribute(a));
    if (attr) {
      const value = JSON.stringify(el.getAttribute(attr));
      if ([...document.querySelectorAll(`[data-testid=${value}],[data-test=${value}],[data-qa=${value}]`)].filter(visible).length === 1) {
        return { testId: el.getAttribute(attr) };
      }
    }
    const role = roleOf(el), name = nameOf(el);
    if (role && name && name.length <= 200 && named.filter(([r, n]) => r === role && n === name).length === 1) return { role, name };
    const css = cssPath(el);
    return css && !/frame/i.test(css) && document.querySelectorAll(css).length === 1 ? { css } : null;
  };
  const elements = [];
  for (const el of document.querySelectorAll(INTERACTIVE)) {
    if (elements.length >= limit) break;
    if (!visible(el)) continue;
    const found = target(el);
    if (!found) continue;
    const r = el.getBoundingClientRect();
    elements.push({ target: found, role: roleOf(el) || el.tagName.toLowerCase(), name: nameOf(el).slice(0, 80),
      ...(r.bottom < 0 || r.top > innerHeight ? { y: Math.max(0, Math.round(r.top + scrollY - innerHeight / 3)) } : {}),
      ...(el.disabled ? { disabled: true } : {}), ...(el.type === 'password' ? { password: true } : {}) });
  }
  return {
    url: location.origin + location.pathname,
    title: document.title.slice(0, 200),
    headings: [...document.querySelectorAll('h1,h2,h3')].filter(visible).map(h => clean(h.innerText).slice(0, 100)).filter(Boolean).slice(0, 20),
    text: clean((document.querySelector('main') ?? document.body)?.innerText).slice(0, 1500),
    elements,
    signInForm: [...document.querySelectorAll('input[type=password]:not([aria-hidden=true])')].some(visible),
    scrollY: Math.round(scrollY),
    maxScrollY: Math.max(0, document.documentElement.scrollHeight - innerHeight),
  };
}

export async function resolveTarget(page, target) {
  if (!target || !Array.isArray(target.candidates) || !bounded(target.candidates.length, 1, 16)) fail('invalidLocator');
  for (const c of target.candidates) {
    const kind = validateCandidate(c);
    let locator;
    if (kind === 'testId') {
      // JSON quoting escapes selector string content, rather than interpolating executable selectors.
      const value = JSON.stringify(c.testId);
      locator = page.locator(`[data-testid=${value}], [data-test=${value}], [data-qa=${value}]`);
    } else if (kind === 'role') locator = page.getByRole(c.role, { name: c.name, exact: true });
    else if (kind === 'text') locator = page.getByText(c.text, { exact: true });
    else locator = page.locator(c.css);
    const visible = locator.filter({ visible: true });
    const count = await visible.count();
    if (count > 1) fail('ambiguousLocator');
    if (count === 1) {
      if (await visible.evaluate(el => /^(IFRAME|FRAME)$/.test(el.tagName))) fail('framesUnsupported');
      return { locator: visible, matched: kind };
    }
  }
  fail('elementNotFound');
}

const delay = ms => new Promise(resolve => setTimeout(resolve, ms));

// At most one delivery every `ms`, always ending on the latest: a page that stops changing sends no more.
export function latestEvery(ms, deliver) {
  let latest, timer = null, at = 0;
  const push = value => {
    latest = value;
    timer ??= setTimeout(() => { timer = null; at = Date.now(); deliver(latest); }, Math.max(0, ms - (Date.now() - at)));
  };
  push.cancel = () => { clearTimeout(timer); timer = null; };
  return push;
}

// The picture of the page for the person to watch.
const PREVIEW = { format: 'jpeg', quality: 70, maxWidth: 1440, maxHeight: 810 };
// The keys a person can send to a page besides what they type.
const STEER_KEY = /^(?:(?:Meta|Control|Alt|Shift)\+)*(?:Enter|Escape|Tab|Backspace|Delete|Arrow(?:Up|Down|Left|Right)|Home|End|PageUp|PageDown|a|z)$/;

// A click can start a navigation after it returns (a redirect to a sign-in page does), and reading
// the page just then fails. That is not a failed step: the read is simply tried again.
const navigating = error => /context was destroyed|frame was detached|navigat/i.test(error?.message ?? '');
export async function whenSettled(read, attempts = 100) {
  for (let attempt = 1; ; attempt++) {
    try { return await read(); }
    catch (error) {
      if (attempt >= attempts || !navigating(error)) throw error;
      await delay(100);
    }
  }
}

// Where a username goes, most specific first. A plain text box only counts if nothing else does.
const USERNAME_FIELDS = ['input[autocomplete="username"]', 'input[autocomplete="email"]', 'input[type="email"]',
  'input[name="username"]', 'input[name="email"]', 'input[type="text"]'];

// What a sign-in form on screen asks for, in order. Runs in the page, and marks each field so it
// can be found again. Only labels and kinds are read, never what is in a field.
export function describeSignInFields(anchor) {
  let scope = anchor.closest('form');
  if (!scope) {
    scope = anchor;
    for (let up = 0; up < 4 && scope.parentElement; up++) scope = scope.parentElement;
  }
  const visible = el => {
    const r = el.getBoundingClientRect(), s = getComputedStyle(el);
    return r.width > 0 && r.height > 0 && s.visibility !== 'hidden';
  };
  const clean = s => (s ?? '').replace(/\s+/g, ' ').trim();
  // Some forms carry a hidden password field of their own, for the browser to fill.
  const fields = [...scope.querySelectorAll('input:not([aria-hidden=true])')].filter(el => visible(el) && !el.disabled && !el.readOnly &&
    ['text', 'email', 'tel', 'number', 'password'].includes((el.getAttribute('type') || 'text').toLowerCase())).slice(0, 6);
  return fields.map((el, index) => {
    el.setAttribute('data-aura-field', String(index));
    const type = (el.getAttribute('type') || 'text').toLowerCase();
    const label = (clean([...(el.labels ?? [])].map(l => l.textContent).join(' ')) || clean(el.getAttribute('aria-label')) ||
      clean(el.getAttribute('placeholder')) || clean(el.getAttribute('name')) || type).slice(0, 60);
    const hint = `${el.getAttribute('autocomplete')} ${el.getAttribute('name')} ${el.id} ${label}`;
    const kind = type === 'password' ? 'password'
      : /one-time|otp|2fa|mfa|verification|security code|auth.?code/i.test(hint) ? 'code'
        : type === 'email' || /user|e-?mail|log.?in|phone/i.test(hint) ? 'username' : 'text';
    return { index, kind, label };
  });
}

// Whether a field is asking for a one-time code. "Postal code", "promo code" and their like are not.
export function isCodeField(info) {
  const words = [info.name, info.id, info.label, info.placeholder, info.autocomplete].filter(Boolean).join(' ');
  if (/one-time-code/i.test(info.autocomplete ?? '')) return true;
  if (/postal|post.?code|zip|promo|coupon|discount|voucher|gift|referral|invite|country|area.?code|dial|sort.?code/i.test(words)) return false;
  return /\botp\b|one.?time|2fa|mfa|totp|(verification|security|authenticator|authentication|confirmation|sms|login|sign.?in|device).{0,16}(code|pin)|(code|pin).{0,16}(sent|texted|emailed)|(\d|six|four)[- ]?digit.{0,12}(code|pin)/i.test(words);
}

// Passwords are typed only over https, or to this machine, which nothing else can listen in on.
export function secureForSignIn(raw) {
  try {
    const url = new URL(raw);
    return url.protocol === 'https:' || (url.protocol === 'http:' && ['localhost', '127.0.0.1'].includes(url.hostname));
  } catch { return false; }
}

// The browser must never offer to keep what Aura types: its own prompt gets filmed, showing the
// username, and its store would be a second copy of the password. Its other offers get filmed too.
export async function quietPreferences(profileDir) {
  const folder = join(profileDir, 'Default'), file = join(folder, 'Preferences');
  let preferences = {};
  try { preferences = JSON.parse(await readFile(file, 'utf8')); } catch { /* A new profile has none. */ }
  preferences.credentials_enable_service = false;
  preferences.credentials_enable_autosignin = false;
  preferences.profile = { ...preferences.profile, password_manager_enabled: false, password_manager_leak_detection: false };
  preferences.autofill = { ...preferences.autofill, profile_enabled: false, credit_card_enabled: false };
  preferences.translate = { ...preferences.translate, enabled: false };
  // A real browser's own bars and notices would take room from the page being filmed.
  preferences.bookmark_bar = { ...preferences.bookmark_bar, show_on_all_tabs: false };
  preferences.brave = { ...preferences.brave, always_show_bookmark_bar_on_ntp: false,
    sidebar: { ...preferences.brave?.sidebar, sidebar_show_option: 3 } };
  await mkdir(folder, { recursive: true });
  await writeFile(file, JSON.stringify(preferences));

  const shared = join(profileDir, 'Local State');
  let state = {};
  try { state = JSON.parse(await readFile(shared, 'utf8')); } catch { /* A new profile has none. */ }
  state.brave = { ...state.brave, p3a: { ...state.brave?.p3a, enabled: false, notice_acknowledged: true },
    stats: { ...state.brave?.stats, reporting_enabled: false } };
  await writeFile(shared, JSON.stringify(state));
}

export class BrowserHost {
  constructor(emit = () => {}) {
    this.emit = emit; this.context = null; this.page = null; this.allowed = new Set();
    this.pointer = { x: 0, y: 0 }; this.chromePid = null; this.scale = null; this.window = null; this.screencast = null;
    this.opener = null; this.refusedAt = null;
    this.preview = null; this.onFrame = null; this.watching = null; this.filming = false;
    this.steering = false; this.viewport = null; this.browserProcess = null; this.personal = false;
    this.choosing = null; this.chooser = null;
    this.showPreview = latestEvery(150, data => {
      try {
        writeFileSync(`${this.preview}.tmp`, data);
        renameSync(`${this.preview}.tmp`, this.preview);
      } catch { /* Nobody to show it to. */ }
      void this.describePreview().catch(() => {});
    });
    this.described = '';
    this.showFrame = latestEvery(40, ({ data, url }) => this.emit({ event: 'frame', data: data.toString('base64'), url }));
  }
  async guard({ allowBlank = false, allowNavigation = false } = {}) {
    if (!this.page || this.page.isClosed()) fail('notRunning');
    // An explicit allowlisted goto can recover a browser error document without interacting with it.
    if (allowNavigation || (allowBlank && this.page.url() === 'about:blank')) return;
    if (!navigationAllowed(this.page.url(), this.allowed)) fail('originRefused');
  }
  async guardDocuments(page) {
    await installDocumentGuard(await this.context.newCDPSession(page), {
      allowed: (url, main) => navigationAllowed(url, this.allowed, !main),
      refused: url => this.emit({ event: 'navigationRefused', url: this.safeURL(url) }),
      failed: () => {
        this.emit({ event: 'closed', reason: 'documentGuardFailed' });
        void this.close().catch(() => {});
      },
    });
  }
  // "Sign in with …" often happens in a window of its own. It is the page being worked on until it
  // closes. One at a time: a second one is closed.
  async adopt(popup) {
    if (popup === this.page) return;
    // With no request routing to stop it first, a window on its way somewhere refused is closed here.
    if (this.personal && !['', 'about:blank'].includes(popup.url()) && !navigationAllowed(popup.url(), this.allowed)) {
      this.emit({ event: 'navigationRefused', url: this.safeURL(popup.url()) });
      await popup.close();
      return;
    }
    const refused = this.refusedAt && Date.now() - this.refusedAt < 5000;
    this.refusedAt = null;
    if (this.opener || refused) { await popup.close(); return; }
    this.opener = this.page;
    this.page = popup;
    this.watchChoosers(popup);
    this.emit({ event: 'popup' });
    popup.on('close', () => {
      if (this.page !== popup) return;
      this.page = this.opener;
      this.opener = null;
      if (this.steering) void this.follow().catch(() => {});
    });
    // It may close before the guard is in place; the route rules have applied from its first request.
    await this.guardDocuments(popup).catch(error => { if (!popup.isClosed()) throw error; });
    if (this.steering && !popup.isClosed()) await this.follow().catch(() => {});
  }
  // A file picker would open in the browser's own window. It never does: the person is asked in Aura,
  // and while the agent has the page nothing is chosen.
  watchChoosers(page) {
    page.on('filechooser', chooser => {
      if (!this.steering) return;
      this.chooser = chooser;
      this.emit({ event: 'files', multiple: chooser.isMultiple() });
    });
  }
  // A drop-down list also opens in the browser's window, so Aura shows its choices instead.
  async listAt(x, y) {
    try {
      const handle = await this.page.evaluateHandle(([x, y]) => document.elementFromPoint(x, y)?.closest('select:not([multiple]):not(:disabled)') ?? null, [x, y]);
      const element = handle.asElement();
      if (!element) return null;
      const list = await element.evaluate(select => ({ selected: select.selectedIndex,
        options: [...select.options].slice(0, 500).map(option => option.label.slice(0, 200)) }));
      return { element, ...list };
    } catch { return null; /* The page is on its way somewhere. */ }
  }
  // A window that was only going somewhere refused is closed, not left blank. Its first request can
  // come before it is a page, which `adopt` then hears of.
  dropPopup(page) {
    const target = page ?? (this.opener ? this.page : null);
    if (target) void target.close().catch(() => {});
    else this.refusedAt = Date.now();
  }
  async launch(c) {
    if (this.context) fail('alreadyRunning');
    this.allowed = validateLaunch(c);
    // While the agent explores, any secure site may be visited; a take keeps to the spec's.
    if (c.openWeb === true) this.allowed = { has: secureForSignIn };
    // Import only at launch: pure validation and locator tests do not require Playwright or Chrome.
    // The signed script lives in the app bundle, not beside the consent-installed dependency.
    const engineRequire = createRequire(resolve(process.cwd(), 'package.json'));
    const { chromium } = engineRequire('playwright-core');
    await quietPreferences(c.profileDir);
    // With a scale the browser draws that many pixels per point, whatever the screen is.
    this.scale = c.scale ?? null; this.window = c.window; this.pagesDir = c.pagesDir ?? null;
    // The person's own browser with Aura's profile, driven through the extension.
    this.personal = !!c.extension; this.keep = Array.isArray(c.keep) ? c.keep : []; this.startURL = c.startURL;
    // A take that records sound lets the browser play it, without waiting for a click; Aura takes
    // the browser's audio itself, so it never reaches the speakers.
    const sound = c.sound === true;
    if (this.personal) await this.openPersonal(c, chromium, sound);
    else await this.openTestBrowser(c, chromium, sound);
    // A silent, always-running output, so there is an audio stream to capture before the page makes
    // its first sound.
    if (sound) await this.context.addInitScript(() => {
      const context = new AudioContext();
      const silence = context.createGain();
      silence.gain.value = 0;
      const source = context.createOscillator();
      source.connect(silence).connect(context.destination);
      source.start();
      void context.resume();
    });
    this.context.setDefaultTimeout(10000);
    this.context.setDefaultNavigationTimeout(20000);
    // Request routing and the document guard cannot share the extension's one debugging session, and
    // the person's browser has no pages of Aura's to serve: there the guard alone holds the rules.
    if (!this.personal) await this.context.route('**/*', async route => {
      const request = route.request();
      if (request.isNavigationRequest()) {
        let frame;
        // Before a popup's first response Playwright may have no Frame at all. Unknown documents are
        // treated as top-level ones, never subframes.
        try { frame = request.frame(); } catch { /* Initial popup request has no Frame yet. */ }
        const main = !frame || frame.parentFrame() === null;
        // Sign-in windows are pages too, held to the same rules about where they may go.
        if (!navigationAllowed(request.url(), this.allowed, !main)) {
          if (main) this.emit({ event: 'navigationRefused', url: this.safeURL(request.url()) });
          await route.abort();
          if (main && (!frame || frame.page() !== (this.opener ?? this.page))) this.dropPopup(frame?.page());
          return;
        }
      }
      if (this.pagesDir && isPage(request.url())) await this.servePage(route);
      else await route.continue();
    });
    await this.guardDocuments(this.page);
    this.watchChoosers(this.page);
    this.context.on('page', popup => { void this.adopt(popup).catch(() => popup.close().catch(() => {})); });
    for (const extra of this.context.pages()) if (extra !== this.page) await extra.close();
    this.page.on('framenavigated', frame => {
      // Closing lets go of the page before the browser has finished with it.
      if (!this.page || frame !== this.page.mainFrame()) return;
      const url = frame.url();
      // A refused network request may commit Chromium's internal error document; it sent no
      // external request and remains non-interactive to the host until an explicit allowlisted goto.
      if (url === 'about:blank' || url === 'chrome-error://chromewebdata/') return;
      if (!navigationAllowed(url, this.allowed)) {
        this.emit({ event: 'navigationRefused', url: this.safeURL(url) });
        // Defense in depth for non-network commits; Fetch is the pre-dispatch origin guard.
        void this.page.close().catch(() => {});
      } else {
        let clean = false;
        try { const u = new URL(url); clean = !u.search && !u.hash; } catch { /* unparseable is not clean */ }
        this.emit({ event: 'navigated', url: this.safeURL(url), clean });
      }
    });
    this.page.on('close', () => this.emit({ event: 'closed', reason: 'pageClosed' }));
    this.context.on('close', () => this.emit({ event: 'closed', reason: 'browserClosed' }));
    const chrome = this.browserProcess ?? processTree().find(p => p.ppid === process.pid && p.name === c.executablePath);
    if (!chrome) fail('chromePIDUnavailable');
    this.chromePid = chrome.pid;
    // Playwright starts persistent contexts at about:blank. ReplayEngine owns all site navigation.
    if (this.page.url() !== 'about:blank') fail('unexpectedStartupPage');
    // What the browser is doing, small, for the person to watch inside Aura.
    this.preview = c.preview ?? null;
    if (this.preview) {
      await this.watch(PREVIEW, data => this.writePreview(data));
    }
    return { chromePid: this.chromePid };
  }
  // The test browser: Playwright starts it, hidden when it is filmed or explored.
  async openTestBrowser(c, chromium, sound) {
    const hidden = this.scale !== null;
    this.context = await chromium.launchPersistentContext(c.profileDir, {
      executablePath: c.executablePath, headless: hidden, serviceWorkers: 'block',
      viewport: { width: c.window.width, height: c.window.height },
      ...(hidden ? { deviceScaleFactor: this.scale } : {}),
      // A dedicated profile can retain an unclean-exit marker after cancellation or a crash, and
      // Chrome's restore bubble would cover the page.
      args: ['--hide-crash-restore-bubble', ...(hidden ? [`--force-device-scale-factor=${this.scale}`] : []),
        ...(sound ? ['--autoplay-policy=no-user-gesture-required'] : [])],
      ignoreDefaultArgs: ['--enable-automation', ...(sound ? ['--mute-audio'] : [])], timeout: 30000,
    });
    this.page = this.context.pages()[0] ?? await this.context.newPage();
    if (hidden) {
      // Sites may turn away a browser that says it is headless.
      const agent = await this.page.evaluate(() => navigator.userAgent);
      const identity = await this.context.newCDPSession(this.page);
      await identity.send('Network.setUserAgentOverride', { userAgent: agent.replace('HeadlessChrome', 'Chrome') });
    }
  }
  // The person's browser, started as it normally is, with Aura's extension to reach it by. Its window
  // stays behind Aura; the page is sized apart from it, so takes come out at their full size.
  async openPersonal(c, chromium, sound) {
    const { directory, script, bridgeDir, hostDirs, window } = c.extension;
    await registerNativeHost({ bridgeDir, script, hostDirs: [join(c.profileDir, 'NativeMessagingHosts'), ...hostDirs] });
    let started;
    try {
      started = await startBrowser({ executable: c.executablePath, args: [
        `--user-data-dir=${c.profileDir}`, `--load-extension=${directory}`, '--no-first-run', '--no-default-browser-check',
        '--hide-crash-restore-bubble',
        // Behind another window it must go on drawing.
        '--disable-backgrounding-occluded-windows', '--disable-renderer-backgrounding', '--disable-background-timer-throttling',
        ...(this.scale > 1 ? [`--force-device-scale-factor=${this.scale}`] : []),
        ...(sound ? ['--autoplay-policy=no-user-gesture-required'] : []),
      ] });
    } catch (error) { fail(['browserExited', 'extensionNotLoaded'].includes(error.message) ? error.message : 'browserFailure'); }
    this.browserProcess = started.child;
    const transport = new ExtensionTransport(started.socket);
    const room = await transport.open({ left: window?.left ?? 40, top: window?.top ?? 40, page: c.window });
    // A take of a page the screen cannot hold would come out cut off.
    if (this.scale > 1 && (room.width < c.window.width || room.height < c.window.height)) fail('screenTooSmall');
    const browser = await chromium.connectOverCDP(transport);
    this.context = browser.contexts()[0];
    this.page = this.context.pages()[0];
    const view = await this.context.newCDPSession(this.page);
    await view.send('Emulation.setDeviceMetricsOverride',
      { width: c.window.width, height: c.window.height, deviceScaleFactor: this.scale ?? 1, mobile: false });
    // A site's service worker would answer its pages without the document guard seeing them.
    await view.send('Network.enable');
    await view.send('Network.setBypassServiceWorker', { bypass: true });
  }
  // The whole address, query included, for Aura to reopen. Events and the agent's view of a page
  // leave the query out, since it can carry codes and tokens.
  address() {
    if (!this.page || this.page.isClosed()) fail('notRunning');
    return { url: this.page.url() };
  }
  // Only files directly in the folder: the name can hold no separator.
  async servePage(route) {
    let name = new URL(route.request().url()).pathname.slice(1), folder = this.pagesDir;
    const beside = dirname(fileURLToPath(import.meta.url));
    let allowed = /^[A-Za-z0-9_-][A-Za-z0-9_.-]*$/;
    // Aura's drawing stage and its libraries ship beside this script, and so does the renderer.
    if (name.startsWith(RENDERER)) { folder = join(beside, 'stage'); name = name.slice(RENDERER.length); allowed = RENDERER_FILE; }
    else if (Object.hasOwn(STAGE_FILES, name)) { folder = beside; name = STAGE_FILES[name]; }
    const type = PAGE_TYPES[name.split('.').pop()?.toLowerCase()];
    if (!allowed.test(name) || !type) return route.fulfill({ status: 404, body: 'Not found' });
    try { return await route.fulfill({ status: 200, contentType: type, body: await readFile(join(folder, name)) }); }
    catch { return route.fulfill({ status: 404, body: 'Not found' }); }
  }
  // Any written page can have parts marked to draw; the diagram pages already carry the stage.
  async stageRuntime() {
    if (!isPage(this.page.url())) fail('drawingNotFound');
    if (!await this.page.evaluate(() => !!window.aura)) await this.page.addScriptTag({ url: `${PAGES_ORIGIN}/aura/stage.js` });
    await this.page.evaluate(() => window.aura.ready);
  }
  async stage({ shown, drawn }) {
    await this.guard();
    if (!partNames(shown) || !partNames(drawn)) fail('invalidDrawing');
    await this.stageRuntime();
    if (!await this.page.evaluate(([shown, drawn]) => window.aura.stage(shown, drawn), [shown, drawn])) fail('drawingNotFound');
    return {};
  }
  async drawing() {
    await this.guard();
    await this.stageRuntime();
    return this.page.evaluate(() => window.aura.describe());
  }
  // A page's animations wait at their first frame until filming has started, so none is missed.
  async hold() {
    if (isPage(this.page.url())) {
      await this.page.evaluate(() => document.getAnimations().forEach(a => { a.pause(); a.currentTime = 0; }));
    }
  }
  async play() {
    await this.guard({ allowBlank: true });
    // A page Aura wrote starts its sounds on this, together with its animations.
    if (isPage(this.page.url())) await this.page.evaluate(() => {
      document.getAnimations().forEach(a => a.play());
      window.dispatchEvent(new Event('aura:play'));
    });
    return {};
  }
  safeURL(raw) {
    // URLs may contain auth codes or tokens. Events contain only origin/path, never query/hash/userinfo.
    try { const u = new URL(raw); return ['http:', 'https:'].includes(u.protocol) ? `${u.origin}${u.pathname}` : 'about:blank'; }
    catch { return 'about:blank'; }
  }
  async loginFields() {
    const password = this.page.locator('input[type=password]:not([aria-hidden=true])').filter({ visible: true });
    for (const selector of USERNAME_FIELDS) {
      const username = this.page.locator(selector).filter({ visible: true });
      if (await username.count() === 1) return { username, password };
    }
    return { username: null, password };
  }
  async signInForm() {
    await this.guard();
    const until = Date.now() + 15000;
    while (true) {
      if (secureForSignIn(this.page.url()) && !isPage(this.page.url())) {
        const found = await whenSettled(async () => {
          const { username, password } = await this.loginFields();
          return !!username || await password.count() === 1;
        });
        if (found) return { host: new URL(this.page.url()).host, fields: await whenSettled(() => this.signInFields()) };
      }
      if (Date.now() >= until) fail('signInFormNotFound');
      await delay(200);
    }
  }
  async signInFields() {
    const { username, password } = await this.loginFields();
    const anchor = await password.count() === 1 ? password : username;
    return anchor ? anchor.evaluate(describeSignInFields) : [];
  }
  // The field a one-time code goes in: one that says so, or the first of a row of one-character boxes.
  async codeField() {
    const fields = this.page.locator('input:not([type=hidden]):not([type=password]):not([type=checkbox]):not([type=radio]):not([aria-hidden=true])')
      .filter({ visible: true });
    const count = Math.min(await fields.count(), 24);
    const boxes = [];
    for (let i = 0; i < count; i++) {
      const field = fields.nth(i);
      const info = await field.evaluate(inputIdentity);
      if (isCodeField(info)) return { field, label: info.accessibleName || info.placeholder || 'Code' };
      if (await field.evaluate(el => el.maxLength === 1)) boxes.push(field);
    }
    return boxes.length >= 4 && boxes.length <= 10 ? { field: boxes[0], label: 'Code' } : null;
  }
  // Only a secure page of a real site is asked for, as with a password.
  async codeForm() {
    await this.guard();
    if (!secureForSignIn(this.page.url()) || isPage(this.page.url())) return {};
    const found = await whenSettled(() => this.codeField());
    return found ? { host: new URL(this.page.url()).host, label: found.label.slice(0, 80) } : {};
  }
  async enterCode({ code, host }) {
    await this.guard();
    if (!text(code, 32) || !/^[A-Za-z0-9 -]+$/.test(code) || !text(host, 512)) fail('invalidCode');
    const stillThere = () => {
      if (!secureForSignIn(this.page.url()) || isPage(this.page.url()) || new URL(this.page.url()).host !== host) fail('signInHostChanged');
    };
    stillThere();
    const found = await this.codeField();
    if (!found) fail('codeFieldNotFound');
    await found.field.fill('');
    await found.field.click();
    stillThere();
    // Typed, not filled: a row of boxes moves along as each is typed into.
    await this.page.keyboard.type(code.replaceAll(/[ -]/g, ''), { delay: 40 });
    await delay(700);
    // Many pages send a complete code by themselves.
    const url = this.page.url();
    if (this.page.url() === url && await found.field.isVisible().catch(() => false)) {
      stillThere();
      await this.submitSignIn(found.field);
    }
    return {};
  }
  // The form's own button, as a person would press; Enter when it is not clear which that is.
  async submitSignIn(password) {
    let button = password.locator('xpath=ancestor::form[1]')
      .locator('button[type=submit], input[type=submit], button:not([type])').filter({ visible: true });
    if (await button.count() !== 1) {
      button = this.page.getByRole('button', { name: /^\s*(sign ?in|log ?in|continue|next|submit|verify|confirm)\s*$/i }).filter({ visible: true });
    }
    if (await button.count() === 1 && await button.isEnabled()) {
      await button.click({ timeout: 5000 }).catch(() => password.press('Enter'));
    } else await password.press('Enter');
  }
  async signIn({ username: name, password: secret, host, others = {} }) {
    await this.guard();
    if (!text(name, 1024) || !text(secret, 1024) || !text(host, 512)) fail('invalidSignIn');
    if (!others || Object.keys(others).length > 4 || !Object.values(others).every(v => text(v, 1024))) fail('invalidSignIn');
    // Checked before each value is typed: a page that moved elsewhere gets nothing.
    const stillThere = () => {
      if (!secureForSignIn(this.page.url()) || isPage(this.page.url()) || new URL(this.page.url()).host !== host) fail('signInHostChanged');
    };
    stillThere();
    const { username, password } = await this.loginFields();
    if (username) await username.fill(name);
    // Anything else the form asks for, such as a workspace, matched by its label.
    for (const field of await this.signInFields()) {
      if ((field.kind === 'text' || field.kind === 'code') && typeof others[field.label] === 'string') {
        stillThere();
        await this.page.locator(`[data-aura-field="${field.index}"]`).fill(others[field.label]);
      }
    }
    if (await password.count() === 0) {
      // Two-page forms ask for the password after the username.
      if (!username) fail('signInFormNotFound');
      await username.press('Enter');
      await password.first().waitFor({ state: 'visible', timeout: 10000 });
    }
    if (await password.count() !== 1) fail('signInFormNotFound');
    stillThere();
    await password.fill(secret);
    stillThere();
    await this.submitSignIn(password);
    return {};
  }
  // The profile is the person's and shared, so only the site being worked on is signed out, and
  // never one Aura could not sign back into. Cookies are removed one by one, leaving the rest as they are.
  async clearSite() {
    const at = secureForSignIn(this.page.url()) && !isPage(this.page.url()) ? this.page.url() : this.startURL;
    const { hostname, origin: site } = new URL(at);
    const related = domain => hostname === domain || hostname.endsWith(`.${domain}`) || domain.endsWith(`.${hostname}`);
    const kept = domain => this.keep.some(k => domain === k || domain.endsWith(`.${k}`));
    const session = await this.context.newCDPSession(this.page);
    const { cookies } = await session.send('Network.getAllCookies');
    for (const { name, domain: held, path, partitionKey } of cookies) {
      const domain = held.replace(/^\./, '');
      if (related(domain) && !kept(domain)) await session.send('Network.deleteCookies', { name, domain: held, path, partitionKey });
    }
    if (kept(hostname)) return session.detach().then(() => ({}));
    await session.send('Storage.clearDataForOrigin', { origin: site,
      storageTypes: 'local_storage,indexeddb,service_workers,cache_storage' });
    await session.detach();
    return {};
  }
  async clearSession() {
    if (!this.context || !this.page) fail('notRunning');
    if (this.personal) return this.clearSite();
    // A replay knows its sites. An exploring browser allows any secure one, so it clears those the
    // profile holds cookies for and the one that is open.
    const origins = new Set(this.allowed instanceof Set ? this.allowed : []);
    for (const cookie of await this.context.cookies()) origins.add(`https://${cookie.domain.replace(/^\./, '')}`);
    if (secureForSignIn(this.page.url())) origins.add(new URL(this.page.url()).origin);
    await this.context.clearCookies();
    const session = await this.context.newCDPSession(this.page);
    for (const origin of origins) {
      await session.send('Storage.clearDataForOrigin', { origin,
        storageTypes: 'local_storage,indexeddb,service_workers,cache_storage' });
    }
    await session.detach();
    return {};
  }
  async ensureSafeInput(locator) {
    const info = await locator.evaluate(inputIdentity);
    if (sensitiveInput(info)) fail('sensitiveInput');
  }
  async focusedInput() {
    const locator = this.page.locator(':focus');
    if (await locator.count()) {
      if (await locator.evaluate(el => /^(IFRAME|FRAME)$/.test(el.tagName))) fail('framesUnsupported');
      await this.ensureSafeInput(locator);
    }
  }
  // Waits for the page to be tall enough, then glides there, as a person scrolling would.
  async glide(locator, to, ownScroller, duration) {
    return locator.evaluate(async (el, { to, ownScroller, duration }) => {
      const scroller = ownScroller ? el : document.scrollingElement;
      if (!scroller) return false;
      const limit = () => ({ x: scroller.scrollWidth - scroller.clientWidth, y: scroller.scrollHeight - scroller.clientHeight });
      // Much of a page can arrive after it has loaded.
      const until = performance.now() + 4000;
      while ((limit().y < to.y - 1 || limit().x < to.x - 1) && performance.now() < until) {
        await new Promise(resolve => setTimeout(resolve, 100));
      }
      const end = { x: Math.max(0, Math.min(to.x, limit().x)), y: Math.max(0, Math.min(to.y, limit().y)) };
      // Asked to go somewhere, on a page with nowhere to go.
      if ((to.y > 1 && limit().y < 1) || (to.x > 1 && limit().x < 1)) return false;
      const start = { x: scroller.scrollLeft, y: scroller.scrollTop };
      // Longer for further, between a beat and a couple of seconds.
      const length = duration ? Math.min(2200, Math.max(600, Math.hypot(end.x - start.x, end.y - start.y) * 0.9)) : 0;
      const began = performance.now();
      await new Promise(resolve => {
        const step = now => {
          const t = length ? Math.min(1, (now - began) / length) : 1;
          const eased = t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2;
          scroller.scrollTo({ left: start.x + (end.x - start.x) * eased, top: start.y + (end.y - start.y) * eased, behavior: 'instant' });
          if (t < 1) requestAnimationFrame(step); else requestAnimationFrame(() => resolve());
        };
        requestAnimationFrame(step);
      });
      return Math.abs(scroller.scrollLeft - end.x) <= 2 && Math.abs(scroller.scrollTop - end.y) <= 2;
    }, { to: { x: to.x, y: to.y }, ownScroller, duration });
  }
  async reveal(locator, pacing) {
    const box = await locator.boundingBox();
    if (pacing.moveSeconds && box && this.window && (box.y < 0 || box.y + box.height > this.window.height)) {
      const scrolled = await this.page.evaluate(() => document.scrollingElement?.scrollTop ?? 0);
      await this.glide(this.page.locator(':root'), { x: 0, y: scrolled + box.y - this.window.height / 2 }, false, 1);
    }
    await locator.scrollIntoViewIfNeeded();
  }
  async moveClick(locator, pacing) {
    await this.reveal(locator, pacing);
    const rect = await locator.boundingBox();
    if (!rect) fail('elementNotVisible');
    const start = this.pointer, end = { x: rect.x + rect.width / 2, y: rect.y + rect.height / 2 };
    // Reject covered elements before issuing raw pointer events.
    await locator.click({ trial: true, timeout: 10000 });
    for (let i = 1; i <= pacing.steps; i++) {
      const t = i / pacing.steps, eased = t * t * (3 - 2 * t);
      this.pointer = { x: start.x + (end.x - start.x) * eased, y: start.y + (end.y - start.y) * eased };
      await this.page.mouse.move(this.pointer.x, this.pointer.y);
      this.emit({ event: 'mouseMoved', ...this.pointer });
      if (pacing.moveSeconds) await delay(pacing.moveSeconds * 1000 / pacing.steps);
    }
    const stillOnTarget = await locator.evaluate((el, point) => {
      const hit = document.elementFromPoint(point.x, point.y);
      return hit === el || el.contains(hit);
    }, end);
    if (!stillOnTarget) fail('elementMovedOrCovered');
    await this.page.mouse.down(); this.emit({ event: 'mouseDown', ...end });
    await this.page.mouse.up(); this.emit({ event: 'mouseUp', ...end });
    return rect;
  }
  async waitTarget(target) {
    const until = Date.now() + 10000;
    while (true) {
      try { return await resolveTarget(this.page, target); }
      catch (e) {
        if ((e.code !== 'elementNotFound' && !navigating(e)) || Date.now() >= until) throw e;
        await delay(100);
      }
    }
  }
  async perform(action, pacing) {
    await this.guard({ allowNavigation: action?.action === 'goto' }); validatePacing(pacing);
    if (!action || typeof action.action !== 'string') fail('invalidAction');
    let rect, matched;
    switch (action.action) {
      case 'goto':
        if (!navigationAllowed(action.url, this.allowed)) fail('originRefused');
        await this.page.goto(action.url, { waitUntil: 'domcontentloaded' }); break;
      case 'click': case 'fill': {
        const result = await this.waitTarget(action.target); matched = result.matched;
        if (action.action === 'fill') {
          if (!action.value || Object.keys(action.value).length !== 1 || typeof action.value.literal !== 'string' ||
              Buffer.byteLength(action.value.literal) > 16384) fail('unresolvedInput');
          // Bound visible typing so the command budget cannot be exceeded by an enormous value.
          if (action.value.literal.length * pacing.typeDelayMs > 60000) fail('typingTooLong');
          await this.ensureSafeInput(result.locator);
        }
        rect = await this.moveClick(result.locator, pacing);
        if (action.action === 'fill') {
          await this.focusedInput(); // A click may focus a different, sensitive field.
          await result.locator.press('ControlOrMeta+A');
          await result.locator.press('Backspace');
          for (const character of action.value.literal) {
            await this.ensureSafeInput(result.locator);
            await this.focusedInput();
            // Playwright types a newline as Enter, which can submit and clear a chat editor.
            // Insert line breaks as text instead, just like a multiline paste.
            if (character === '\n' || character === '\r') {
              await this.page.keyboard.insertText(character);
              if (pacing.typeDelayMs) await delay(pacing.typeDelayMs);
            } else {
              await result.locator.pressSequentially(character, { delay: pacing.typeDelayMs });
            }
          }
        }
        break;
      }
      case 'press':
        if (!text(action.key, 128) || !/^(?:(?:ControlOrMeta|Control|Meta|Alt|Shift)\+)*(?:Enter|Escape|Tab|Backspace|Delete|ArrowUp|ArrowDown|ArrowLeft|ArrowRight|Home|End|PageUp|PageDown|Space)$/.test(action.key)) fail('invalidKey');
        await this.focusedInput(); await this.page.keyboard.press(action.key); break;
      case 'scroll': {
        if (!action.to || !bounded(action.to.x, -10000000, 10000000) || !bounded(action.to.y, -10000000, 10000000)) fail('invalidScroll');
        const result = action.to.target == null ? null : await resolveTarget(this.page, action.to.target);
        if (result) matched = result.matched;
        const reached = await this.glide(result?.locator ?? this.page.locator(':root'), action.to,
          action.to.target != null, pacing.moveSeconds);
        if (!reached) fail('scrollPositionNotReached');
        break;
      }
      case 'draw': case 'trace': {
        if (!partNames(action.ids) || !bounded(action.seconds ?? 0, 0, 30)) fail('invalidDrawing');
        await this.stageRuntime();
        rect = await this.page.evaluate(([kind, ids, seconds]) => window.aura[kind](ids, seconds),
          [action.action, action.ids, action.seconds ?? 0]);
        if (!rect) fail('drawingNotFound');
        break;
      }
      case 'wait':
        if (!bounded(action.seconds, 0, 120)) fail('invalidWait');
        await delay(action.seconds * 1000); break;
      default: fail('unknownAction');
    }
    await this.guard();
    return { rect, matched };
  }
  async check(expectation, timeout) {
    if (!this.page || this.page.isClosed()) fail('notRunning');
    if (!expectation || (!expectation.url && !expectation.visible) || !bounded(timeout, 0, 120)) fail('invalidExpectation');
    if (expectation.url) {
      if (!text(expectation.url, 8192) || (expectation.url.startsWith('/') ? expectation.url.startsWith('//') : !this.allowed.has(origin(expectation.url)))) fail('invalidExpectation');
    }
    if (expectation.visible) validateCandidate(expectation.visible);
    const until = Date.now() + timeout * 1000;
    do {
      let satisfied = true;
      if (expectation.url) {
        const url = new URL(this.page.url());
        satisfied = expectation.url.startsWith('/') ? `${url.pathname}${url.search}${url.hash}` === expectation.url : url.href === new URL(expectation.url).href;
      }
      if (expectation.visible) {
        try { await resolveTarget(this.page, { candidates: [expectation.visible] }); }
        catch (e) { if (e.code !== 'elementNotFound' && !navigating(e)) throw e; satisfied = false; }
      }
      if (satisfied) return { satisfied: true };
      if (Date.now() >= until) break;
      await delay(Math.min(100, until - Date.now()));
    } while (true);
    return { satisfied: false };
  }
  // Every new picture of the page becomes a numbered file, complete before it can be seen.
  async startFrames({ dir }) {
    await this.guard({ allowBlank: true });
    if (!text(dir, 8192) || !dir.startsWith('/') || this.scale === null || this.filming) fail('invalidFrames');
    this.filming = true;
    await this.hold();
    let count = 0;
    await this.watch({ format: 'jpeg', quality: 92, maxWidth: Math.round(this.window.width * this.scale),
      maxHeight: Math.round(this.window.height * this.scale) }, (data, { timestamp: drawn } = {}) => {
      try {
        // The name carries when the browser drew the frame, so Aura can tell how late it arrives.
        const name = join(dir, `${String(++count).padStart(8, '0')}-${Math.round((drawn ?? Date.now() / 1000) * 1000)}`);
        writeFileSync(`${name}.tmp`, data);
        renameSync(`${name}.tmp`, `${name}.jpg`);
      } catch { /* The recording ended and took the folder with it. */ }
      this.writePreview(data);
    });
    return {};
  }
  // A page has one screencast: a take's full-size one replaces the preview's, and feeds both.
  async watch(options, onFrame) {
    if (this.screencast) await this.screencast.send('Page.stopScreencast');
    else {
      const session = this.screencast = await this.context.newCDPSession(this.page);
      session.on('Page.screencastFrame', frame => {
        this.onFrame?.(Buffer.from(frame.data, 'base64'), frame.metadata);
        void session.send('Page.screencastFrameAck', { sessionId: frame.sessionId }).catch(() => {});
      });
    }
    this.onFrame = onFrame; this.watching = options;
    await this.screencast.send('Page.startScreencast', options);
  }
  // The pictures come from the page being worked on, which changes while a sign-in popup is open.
  async follow() {
    const old = this.screencast;
    if (!old) return;
    this.screencast = null;
    await old.detach().catch(() => {});
    await this.watch(this.watching, this.onFrame);
  }
  // The tab's title and address, for the frame Aura draws around the picture.
  async describePreview() {
    if (!this.page) return;
    const description = JSON.stringify({ title: (await this.page.title()).slice(0, 200), url: this.safeURL(this.page.url()) });
    if (description === this.described) return;
    this.described = description;
    writeFileSync(`${this.preview}.json.tmp`, description);
    renameSync(`${this.preview}.json.tmp`, `${this.preview}.json`);
  }
  writePreview(data) {
    if (this.preview) this.showPreview(data);
  }
  // The person uses the page through Aura's own view of it: pictures go out large and often, and
  // their clicks and keys come in. Neither is kept, and the preview file is left as it was.
  async steer({ on }) {
    if (!this.page || this.page.isClosed()) fail('notRunning');
    if (this.filming) fail('busy');
    this.steering = on === true;
    this.choosing = null; this.chooser = null;
    this.showFrame.cancel(); this.showPreview.cancel();
    if (this.steering) {
      await this.watch({ format: 'jpeg', quality: 80, maxWidth: this.window.width, maxHeight: this.window.height },
        (data, metadata) => {
          if (!this.steering || !this.page) return;
          this.viewport = { width: metadata.deviceWidth, height: metadata.deviceHeight };
          this.showFrame({ data, url: this.safeURL(this.page.url()) });
        });
    } else if (this.preview) await this.watch(PREVIEW, data => this.writePreview(data));
    else await this.screencast?.send('Page.stopScreencast');
    return {};
  }
  // Positions arrive as fractions of the picture. Ignored unless the person has the page.
  async input(i) {
    if (!this.steering || !this.page || this.page.isClosed()) return;
    const { mouse, keyboard } = this.page;
    switch (i?.kind) {
      case 'move': case 'down': case 'up': case 'wheel': {
        if (!this.viewport || !bounded(i.x, 0, 1) || !bounded(i.y, 0, 1)) return;
        const at = [i.x * this.viewport.width, i.y * this.viewport.height];
        if (i.kind === 'down' && i.button !== 'right') {
          const list = await this.listAt(...at);
          if (list) {
            this.choosing = list.element;
            this.emit({ event: 'choose', options: list.options, selected: list.selected, x: i.x, y: i.y });
            return;
          }
        }
        await mouse.move(...at);
        const press = { button: i.button === 'right' ? 'right' : 'left', clickCount: bounded(i.clicks, 1, 3) ? i.clicks : 1 };
        if (i.kind === 'down') await mouse.down(press);
        else if (i.kind === 'up') await mouse.up(press);
        else if (i.kind === 'wheel' && bounded(i.dx, -10000, 10000) && bounded(i.dy, -10000, 10000)) await mouse.wheel(i.dx, i.dy);
        return;
      }
      case 'key': if (STEER_KEY.test(i.key)) await keyboard.press(i.key); return;
      case 'type': if (text(i.text, 64)) await keyboard.type(i.text); return;
      case 'paste': if (text(i.text, 16384)) await keyboard.insertText(i.text); return;
      case 'back': {
        // Never back to the blank page the browser started on.
        const { entries, currentIndex } = await this.screencast.send('Page.getNavigationHistory');
        if (currentIndex > 0 && entries[currentIndex - 1].url !== 'about:blank') await this.page.goBack({ waitUntil: 'commit' });
        return;
      }
      case 'forward': await this.page.goForward({ waitUntil: 'commit' }); return;
      case 'reload': await this.page.reload({ waitUntil: 'commit' }); return;
      case 'choose': {
        const list = this.choosing; this.choosing = null;
        if (list && Number.isInteger(i.index) && bounded(i.index, 0, 499)) await list.selectOption({ index: i.index });
        return;
      }
      case 'files': {
        const chooser = this.chooser; this.chooser = null;
        if (chooser && Array.isArray(i.paths) && i.paths.length <= 20 && i.paths.every(absolute)) await chooser.setFiles(i.paths);
        return;
      }
    }
  }
  async inspect() {
    await this.guard({ allowBlank: true });
    return whenSettled(() => this.page.evaluate(`(() => {\n${inputIdentity}\nreturn (${inspectPage})(inputIdentity, 150);\n})()`));
  }
  async screenshot() {
    await this.guard({ allowBlank: true });
    const image = await whenSettled(() => this.page.screenshot({ type: 'jpeg', quality: 55 }));
    return { jpeg: image.toString('base64') };
  }
  // Animated scenes: the renderer's page loads the scene written beside it, then is asked for
  // pictures. Large results go to files, so the answers stay small.
  async scene({ call, options, output }) {
    await this.guard({ allowBlank: true, allowNavigation: true });
    if (!this.pagesDir) fail('invalidRequest');
    if (call === 'open') {
      await this.page.goto(`${PAGES_ORIGIN}/${RENDERER}index.html`);
      await this.page.waitForFunction(() => !!window.auraStage, null, { timeout: 30000 });
    } else if (call !== 'sheet' && call !== 'encode') fail('unknownCommand');
    const result = await this.page.evaluate(([call, options]) => window.auraStage[call](options), [call, options ?? {}]);
    if (result.problem) return { problem: result.problem };
    if (call === 'open') return { answer: JSON.stringify(result) };
    if (!text(output, 8192) || !output.startsWith('/')) fail('invalidRequest');
    if (call === 'sheet') await writeFile(output, Buffer.from(result.jpeg, 'base64'));
    else {
      await appendFile(output, Buffer.from(result.data, 'base64'));
      if (result.description) await writeFile(`${output}.avcc`, Buffer.from(result.description, 'base64'));
      this.writePreview(Buffer.from(result.preview, 'base64'));
    }
    return {};
  }
  async command(c) {
    switch (c.cmd) {
      case 'scene': return this.scene(c);
      case 'launch': return this.launch(c);
      case 'perform': return this.perform(c.action, c.pacing);
      case 'check': return this.check(c.expectation, c.timeout);
      case 'startFrames': return this.startFrames(c);
      case 'play': return this.play();
      case 'stage': return this.stage(c);
      case 'drawing': return this.drawing();
      case 'signInForm': return this.signInForm();
      case 'signIn': return this.signIn(c);
      case 'codeForm': return this.codeForm();
      case 'enterCode': return this.enterCode(c);
      case 'clearSession': return this.clearSession();
      case 'steer': return this.steer(c);
      case 'inspect': return this.inspect();
      case 'address': return this.address();
      case 'screenshot': return this.screenshot();
      case 'close': await this.close(); return {};
      default: fail('unknownCommand');
    }
  }
  async close() {
    const context = this.context; this.context = null; this.page = null; this.opener = null; this.screencast = null;
    this.filming = false; this.steering = false; this.onFrame = null; this.showPreview.cancel(); this.showFrame.cancel();
    const child = this.browserProcess; this.browserProcess = null;
    if (!child) return context?.close();
    await context?.browser()?.close().catch(() => {});
    await stopBrowser(child);

  }
}

function processTree() {
  try {
    return execFileSync('/bin/ps', ['-axo', 'pid=,ppid=,comm='], { encoding: 'utf8', timeout: 1000, maxBuffer: 4 * MAX_LINE })
      .trim().split('\n').map(line => { const m = line.trim().match(/^(\d+)\s+(\d+)\s+(.+)$/); return m ? { pid: +m[1], ppid: +m[2], name: m[3] } : null; }).filter(Boolean);
  } catch { return []; }
}
function killChildren() {
  const tree = processTree(), descendants = new Set([process.pid]);
  for (let n = 0; n < tree.length; n++) for (const p of tree) if (descendants.has(p.ppid)) descendants.add(p.pid);
  for (const pid of [...descendants].reverse()) if (pid !== process.pid) { try { process.kill(pid, 'SIGKILL'); } catch {} }
}

export function runStdio() {
  const write = value => {
    // A reader that has fallen behind misses pictures rather than queueing them.
    if (value.event === 'frame' && process.stdout.writableLength > 2 * MAX_LINE) return;
    process.stdout.write(`${JSON.stringify(value)}\n`);
  };
  const host = new BrowserHost(write);
  let busy = false, stopping = false, inputs = Promise.resolve();
  const shutdown = () => {
    if (stopping) return; stopping = true;
    // A wedged Playwright close must not leave the dedicated Chrome profile/process alive.
    // The person's browser is given time to write what they signed into.
    const timer = setTimeout(() => { killChildren(); process.exit(0); }, host.browserProcess ? 5000 : 1000);
    void host.close().catch(() => {}).finally(() => { clearTimeout(timer); killChildren(); process.exit(0); });
  };
  process.on('SIGTERM', shutdown); process.on('SIGINT', shutdown); process.on('disconnect', shutdown);
  process.on('exit', killChildren);
  const rl = createInterface({ input: process.stdin, crlfDelay: Infinity });
  // Bound an unterminated line too; readline alone would retain unbounded input.
  let pendingBytes = 0;
  process.stdin.on('data', chunk => {
    for (const byte of chunk) { if (byte === 10) pendingBytes = 0; else if (++pendingBytes > MAX_LINE) { shutdown(); return; } }
  });
  rl.on('close', shutdown);
  rl.on('line', line => {
    if (stopping) return;
    let c;
    try { if (Buffer.byteLength(line) > MAX_LINE) fail('invalidRequest'); c = JSON.parse(line); }
    catch { write({ id: null, ok: false, error: 'invalidRequest' }); return; }
    // What the person does to the page: in order, and unanswered.
    if (c?.cmd === 'input') { inputs = inputs.then(() => host.input(c.input)).catch(() => {}); return; }
    if (!Number.isSafeInteger(c?.id) || c.id < 1) { write({ id: null, ok: false, error: 'invalidRequest' }); return; }
    if (c.cmd === 'close' && busy) { shutdown(); return; }
    if (busy) { write({ id: c.id, ok: false, error: 'busy' }); return; }
    busy = true;
    const budget = c.cmd === 'perform' || c.cmd === 'scene' ? 135000 : c.cmd === 'check' && bounded(c.timeout, 0, 120) ? c.timeout * 1000 + 5000 : 35000;
    const timer = setTimeout(() => { write({ id: c.id, ok: false, error: 'timedOut' }); shutdown(); }, budget);
    // Handing back waits for what was already on its way to the page.
    const run = c.cmd === 'steer' ? inputs.then(() => host.command(c)) : host.command(c);
    void run.then(result => write({ id: c.id, ok: true, ...result }), error => {
      // Playwright errors include values, DOM snippets and URLs. Never send or log their messages.
      write({ id: c.id, ok: false, error: error instanceof HostError ? error.code : 'browserFailure' });
      if (c.cmd === 'launch') shutdown();
    }).finally(() => { clearTimeout(timer); busy = false; if (c.cmd === 'close') shutdown(); });
  });
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) runStdio();
