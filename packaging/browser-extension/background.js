// Carries Zeus's requests to the pages the person allowed. Zeus sees and touches no other tab.
const api = globalThis.browser ?? chrome;
const HOST = 'dev.danslab.zeus.browser';
const VERSION = 1;
const OPERATIONS = new Set(['read', 'fill', 'fill_vault', 'select', 'check', 'click', 'scroll']);
const PAGE_TIMEOUT = 5000, LOAD_TIMEOUT = 4000, REMEMBERED = 200;

let port = null;
let isRetrying = false;
/// Requests that were already begun. A repeated one after a lost connection must not be carried out again.
const begun = new Set();
const cancelled = new Set();

const fail = (code, message, extra = {}) => ({ ok: false, code, message, ...extra });
const later = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds));

function connect() {
  if (port) return;
  try { port = api.runtime.connectNative(HOST); } catch { port = null; return retry(); }
  const own = port;
  own.onMessage.addListener(async (request) => {
    const answer = await handle(request).catch((error) => fail('failed', String(error?.message ?? error)));
    // An answer for a connection that is gone must not reach another one.
    if (port === own) own.postMessage({ ...answer, id: request.id, v: VERSION });
  });
  own.onDisconnect.addListener(() => {
    lastProblem = api.runtime.lastError?.message ?? null;
    if (port === own) port = null;
    retry();
  });
  own.postMessage({ event: 'hello', v: VERSION, extension: api.runtime.getManifest().version, agent: navigator.userAgent });
}

let lastProblem = null;

function retry() {
  if (isRetrying) return;
  isRetrying = true;
  setTimeout(() => { isRetrying = false; connect(); }, 3000);
}

async function handle(request) {
  if (request.v !== VERSION) return fail('version', `This extension speaks version ${VERSION}. Update Zeus and the extension.`);
  if (request.op === 'cancel') { cancelled.add(request.target); return { ok: true }; }
  if (request.op === 'status') {
    const origins = (await api.permissions.getAll()).origins ?? [];
    const allSites = origins.includes('https://*/*') || origins.includes('<all_urls>');
    return { ok: true, sites: origins, allSites };
  }
  if (request.op === 'tabs') return { ok: true, tabs: await allowedTabs() };
  if (!OPERATIONS.has(request.op)) return fail('unknown_operation', `Unknown operation ${request.op}.`);
  if (begun.has(request.id)) return fail('repeated', 'This request was already begun.', { sent: true });
  begun.add(request.id);
  if (begun.size > REMEMBERED) begun.delete(begun.values().next().value);

  const tab = await api.tabs.get(request.tab).catch(() => null);
  if (!tab) return fail('tab_gone', 'The tab was closed.');
  if (tab.incognito) return fail('private', 'Private windows are left alone.');
  if (!(await isAllowed(tab.url))) return fail('not_allowed', 'The person has not allowed Zeus on this site.');
  if (request.op === 'read') return read(tab);

  if (cancelled.delete(request.id)) return fail('cancelled', 'Cancelled before anything was done.');
  const opened = [];
  const noteTab = (one) => { if (one.openerTabId === tab.id) opened.push(one.id); };
  api.tabs.onCreated.addListener(noteTab);
  try {
    const answer = await run(tab.id, { frameIds: [request.frame ?? 0] }, request);
    if (!answer.ok || request.op !== 'click') return answer;
    await settle(tab.id);
    const isOpen = await api.tabs.get(tab.id).then(() => true, () => false);
    return { ...answer, opened, isOpen };
  } finally {
    api.tabs.onCreated.removeListener(noteTab);
  }
}

async function isAllowed(url) {
  if (!/^https?:/.test(url ?? '')) return false;
  const { origin, protocol } = new URL(url);
  const stored = await api.storage?.local?.get?.('deniedOrigins').catch(() => null);
  const denied = Array.isArray(stored?.deniedOrigins) ? stored.deniedOrigins : [];
  const normalized = origin.replace(/:\d+$/, '');
  if (denied.includes(origin) || denied.includes(normalized)) return false;
  if (await api.permissions.contains({ origins: [`${normalized}/*`] })) return true;
  return api.permissions.contains({ origins: [`${protocol}//*/*`] });
}

async function allowedTabs() {
  const focused = await api.windows.getLastFocused().catch(() => null);
  const found = [];
  for (const tab of await api.tabs.query({})) {
    // The browser hides the address of every tab on a site that was not allowed.
    if (tab.incognito || !(await isAllowed(tab.url))) continue;
    found.push({ tab: tab.id, title: tab.title ?? '', url: tab.url.split(/[?#]/)[0], isActive: tab.active, isFront: tab.active && tab.windowId === focused?.id });
  }
  return found;
}

async function read(tab) {
  const frames = await Promise.race([inject(tab.id, { allFrames: true }, { op: 'read' }), later(PAGE_TIMEOUT)]);
  if (!frames) return fail('no_answer', 'The page does not answer. It may show a message of its own.');
  const documents = frames.filter((one) => one.result?.ok).map((one) => ({ ...one.result, frame: one.frameId }));
  if (!documents.length) return fail('unreadable', 'The page cannot be read.');
  const inside = documents.reduce((sum, one) => sum + one.frames, 0);
  return {
    ok: true, tab: tab.id, title: tab.title ?? '', documents,
    // Frames of sites that were not allowed. They are named, not guessed at.
    unreadableFrames: Math.max(0, inside - (documents.length - 1)),
  };
}

async function inject(tabId, where, request) {
  const target = { tabId, ...where };
  await api.scripting.executeScript({ target, files: ['page.js'] });
  return api.scripting.executeScript({ target, func: (one) => globalThis.zeusPage(one), args: [request] });
}

async function run(tabId, where, request) {
  const { op, document, element, signature, value } = request;
  const plain = { op, document: document ?? null, element: element ?? null, signature: signature ?? null, value: value ?? null };
  try {
    const frames = await Promise.race([inject(tabId, where, plain), later(PAGE_TIMEOUT)]);
    if (frames?.[0]?.result) return frames[0].result;
    return fail('no_answer', 'The page did not say what became of it.', { sent: true });
  } catch (error) {
    // The page went away while it was being changed: nobody knows whether it arrived.
    return fail('interrupted', String(error?.message ?? error), { sent: true });
  }
}

/// Waits until the page that a click led to is there.
async function settle(tabId) {
  await later(150);
  const until = Date.now() + LOAD_TIMEOUT;
  while (Date.now() < until) {
    const tab = await api.tabs.get(tabId).catch(() => null);
    if (!tab || tab.status === 'complete') return;
    await later(50);
  }
}

api.runtime.onMessage.addListener((message, sender, reply) => {
  // Only the extension's own window may ask.
  if (sender.id !== api.runtime.id || sender.tab) return false;
  if (message === 'state') {
    connect();
    later(300).then(() => reply({ isConnected: port !== null, problem: lastProblem }));
    return true;
  }
  return false;
});

api.runtime.onStartup.addListener(connect);
api.runtime.onInstalled.addListener(connect);
api.alarms.create('zeus', { periodInMinutes: 1 });
api.alarms.onAlarm.addListener(connect);
connect();
