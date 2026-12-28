const api = globalThis.browser ?? chrome;
const site = document.getElementById('site'), state = document.getElementById('state'), allow = document.getElementById('allow'), allowAll = document.getElementById('allow-all');
const ALL_ORIGINS = ['https://*/*', 'http://*/*'];

async function show() {
  const [tab] = await api.tabs.query({ active: true, currentWindow: true });
  const { isConnected } = await api.runtime.sendMessage('state');
  const connection = isConnected ? 'Zeus is connected.' : 'Zeus is not connected. Run "zeus browser install" and restart the browser.';
  const hasAllSites = await api.permissions.contains({ origins: ALL_ORIGINS });
  allowAll.textContent = hasAllSites ? 'Revoke all-websites access' : 'Allow Zeus on ALL websites';
  allowAll.className = hasAllSites ? '' : 'main';
  allowAll.onclick = async () => {
    await (hasAllSites ? api.permissions.remove({ origins: ALL_ORIGINS }) : api.permissions.request({ origins: ALL_ORIGINS }));
    await show();
  };
  if (!/^https?:/.test(tab?.url ?? '')) {
    state.textContent = `${connection} ${hasAllSites ? 'All websites are allowed.' : 'This page cannot be used with Zeus.'}`;
    return;
  }
  const { protocol, hostname } = new URL(tab.url), origins = [`${protocol}//${hostname}/*`];
  const isAllowed = hasAllSites || (await api.permissions.contains({ origins }));
  site.textContent = hostname;
  state.textContent = `${isAllowed ? 'Zeus may read and fill in this site.' : 'Zeus cannot see this site.'} ${connection}`;
  allow.hidden = false;
  allow.textContent = isAllowed && !hasAllSites ? 'Stop allowing this site' : hasAllSites ? 'Allowed via all-websites' : 'Allow Zeus on this site';
  allow.disabled = hasAllSites;
  allow.className = isAllowed ? '' : 'main';
  // The browser asks the person again before it allows it.
  allow.onclick = async () => {
    if (hasAllSites) return;
    await (isAllowed ? api.permissions.remove({ origins }) : api.permissions.request({ origins }));
    await show();
  };
}

show();
