// Keeps a native-messaging connection to the FocusLock guard open.
// The guard daemon treats "Chrome running but focuslock-host not running" as the
// extension being disabled, and blocks the sites system-wide. So this port is the heartbeat.
importScripts("sites.js");

const HOST = "com.focuslock.host";
let port = null;

function setStatus(status) {
  chrome.storage.local.set({ guard: { ...status, at: Date.now() } });
}

function connect() {
  try {
    port = chrome.runtime.connectNative(HOST);
  } catch (e) {
    setStatus({ connected: false, error: String(e) });
    setTimeout(connect, 5000);
    return;
  }
  port.onMessage.addListener((msg) => {
    if (msg.type === "config") {
      if (msg.config && typeof msg.config === "object") chrome.storage.local.set({ config: msg.config });
      setStatus({ connected: true, daemon: msg.daemon || null, configError: msg.error || null });
    }
  });
  port.onDisconnect.addListener(() => {
    setStatus({ connected: false, error: chrome.runtime.lastError?.message || "disconnected" });
    port = null;
    setTimeout(connect, 5000);
  });
}

// Expire unlocks and clear stale pending requests.
async function sweep() {
  const { unlocks = {} } = await chrome.storage.local.get("unlocks");
  const now = Date.now();
  let changed = false;
  for (const [k, u] of Object.entries(unlocks)) {
    const stale = (u.state === "active" && u.expiresAt <= now) ||
                  (u.state === "pending" && u.readyAt + 30 * 60 * 1000 <= now); // must confirm within 30 min of ready
    if (stale) { delete unlocks[k]; changed = true; }
  }
  if (changed) chrome.storage.local.set({ unlocks });
}

chrome.alarms.create("sweep", { periodInMinutes: 0.5 });
chrome.alarms.onAlarm.addListener((a) => { if (a.name === "sweep") sweep(); });
chrome.runtime.onStartup.addListener(sweep);
chrome.runtime.onInstalled.addListener(async () => {
  const { config } = await chrome.storage.local.get("config");
  if (!config) await chrome.storage.local.set({ config: FL_DEFAULT_CONFIG });
  sweep();
});

connect();
