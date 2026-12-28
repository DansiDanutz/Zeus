const api = globalThis.browser ?? chrome;
const site = document.getElementById('site'), state = document.getElementById('state'), allow = document.getElementById('allow');

async function show() {
  const [tab] = await api.tabs.query({ active: true, currentWindow: true });
  const { isConnected } = await api.runtime.sendMessage('state');
  const connection = isConnected ? 'Zeus is connected.' : 'Zeus is not connected. Run "zeus browser install" and restart the browser.';
  if (!/^https?:/.test(tab?.url ?? '')) {
    state.textContent = `${connection} This page cannot be used with Zeus.`;
    return;
  }
  const { protocol, hostname } = new URL(tab.url), origins = [`${protocol}//${hostname}/*`];
  const isAllowed = await api.permissions.contains({ origins });
  site.textContent = hostname;
  state.textContent = `${isAllowed ? 'Zeus may read and fill in this site.' : 'Zeus cannot see this site.'} ${connection}`;
  allow.hidden = false;
  allow.textContent = isAllowed ? 'Stop allowing this site' : 'Allow Zeus on this site';
  allow.className = isAllowed ? '' : 'main';
  // The browser asks the person again before it allows it.
  allow.onclick = async () => {
    await (isAllowed ? api.permissions.remove({ origins }) : api.permissions.request({ origins }));
    await show();
  };
}

show();
