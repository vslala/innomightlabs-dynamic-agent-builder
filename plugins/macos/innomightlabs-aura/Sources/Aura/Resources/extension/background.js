// Aura's hands in this browser. It forwards DevTools messages between the tabs Aura works in and the
// native host, and does the one thing a page's DevTools cannot: opening a window to work in.
const port = chrome.runtime.connectNative('com.innomightlabs.aura.browser');
const attached = new Set();
let parts = [];

// In a browser Aura did not start there is nobody to connect to. That is not an error to report.
port.onDisconnect.addListener(() => void chrome.runtime.lastError);

port.onMessage.addListener(message => {
  // The browser limits what a native host may send at once, so a large message comes in parts.
  if (message.part !== undefined) {
    parts.push(message.part);
    if (!message.last) return;
    message = JSON.parse(parts.join(''));
    parts = [];
  }
  void handle(message);
});

async function handle({ id, method, params = {}, tabId, sessionId }) {
  try {
    const result = method.startsWith('Aura.')
      ? await aura[method.slice(5)](params, tabId)
      : await chrome.debugger.sendCommand(sessionId ? { tabId, sessionId } : { tabId }, method, params);
    port.postMessage({ id, result: result ?? {} });
  } catch (error) {
    port.postMessage({ id, error: String(error?.message ?? error) });
  }
}

async function attach(tabId) {
  attached.add(tabId);
  await chrome.debugger.attach({ tabId }, '1.3');
  const { targetInfo } = await chrome.debugger.sendCommand({ tabId }, 'Target.getTargetInfo');
  return { tabId, targetInfo };
}

const settle = () => new Promise(resolve => setTimeout(resolve, 400));

// Pictures of a page are of everything in its window, so the window is sized until it holds the page
// exactly. How much its frame takes differs between browsers, so it is measured, not assumed.
async function fit(tabId, windowId, page) {
  let size;
  for (let attempt = 0; attempt < 5; attempt++) {
    await settle();
    const { result } = await chrome.debugger.sendCommand({ tabId }, 'Runtime.evaluate',
      { expression: '[innerWidth, innerHeight]', returnByValue: true });
    size = { width: result.value[0], height: result.value[1] };
    if (size.width === page.width && size.height === page.height) break;
    const window = await chrome.windows.get(windowId);
    await chrome.windows.update(windowId,
      { width: window.width + page.width - size.width, height: window.height + page.height - size.height });
  }
  return size;
}

const aura = {
  // A blank window of Aura's own, with no tab strip so the page gets the room. What the profile
  // brought back is closed: what the person signed into is in the profile, not in its tabs.
  async open({ left, top, page }) {
    // The browser's own starting window may not be up yet, and would arrive after the others were closed.
    for (let wait = 0; wait < 8 && !(await chrome.windows.getAll()).length; wait++) await settle();
    const create = place => chrome.windows.create(
      { url: 'about:blank', type: 'popup', width: page.width, height: page.height + 90, ...place });
    // A place mostly off the screen is refused; the browser then chooses.
    const tab = (await create({ left, top }).catch(() => create({}))).tabs[0];
    // Tabs of a restored session can still be arriving, and one coming to the front would hide ours.
    for (let round = 0; round < 8; round++) {
      const others = (await chrome.tabs.query({})).filter(other => other.id !== tab.id);
      if (!others.length && round > 0) break;
      for (const other of others) await chrome.tabs.remove(other.id).catch(() => {});
      await settle();
    }
    const opened = await attach(tab.id);
    return { ...opened, userAgent: navigator.userAgent, room: await fit(tab.id, tab.windowId, page) };
  },
};

// Listening for these is what starts this worker each time the browser does.
chrome.runtime.onStartup.addListener(() => {});
chrome.runtime.onInstalled.addListener(() => {});

// A window a page opens, to sign in with another account, is worked in too.
chrome.tabs.onCreated.addListener(async tab => {
  if (tab.openerTabId === undefined || !attached.has(tab.openerTabId)) return;
  try {
    port.postMessage({ event: 'popup', openerTabId: tab.openerTabId, ...await attach(tab.id) });
  } catch { /* It closed before it could be reached. */ }
});

chrome.tabs.onRemoved.addListener(tabId => {
  if (attached.delete(tabId)) port.postMessage({ event: 'tabClosed', tabId });
});

chrome.debugger.onEvent.addListener(({ tabId, sessionId }, method, params) => {
  port.postMessage({ event: 'cdp', tabId, sessionId, method, params });
});

// The person can stop the debugging from the browser's own bar, which ends Aura's use of it.
chrome.debugger.onDetach.addListener(({ tabId }, reason) => {
  if (reason === 'canceled_by_user' && attached.delete(tabId)) port.postMessage({ event: 'stopped' });
});
