importScripts("config.js");

const ENDPOINT = "http://127.0.0.1:47615";
const FRAME_TTL_MS = 25_000;

// key: `${tabId}:${frameId}` -> { tabUrl, frameUrl, expiresAt }
const activeMicFrames = new Map();

function postJSON(path, payload) {
  fetch(`${ENDPOINT}${path}`, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "X-Autostart-Token": TOKEN,
    },
    body: JSON.stringify(payload),
  }).catch(() => {}); // app not running: nothing to do
}

function syncChromeMic() {
  const now = Date.now();
  const sources = [];
  for (const [key, entry] of activeMicFrames) {
    if (entry.expiresAt <= now) {
      activeMicFrames.delete(key);
    } else {
      sources.push({ tabUrl: entry.tabUrl, frameUrl: entry.frameUrl });
    }
  }
  postJSON("/chrome-mic", { sources });
}

chrome.runtime.onMessage.addListener((msg, sender) => {
  if (msg === "in-call" || msg?.type === "meet-in-call") {
    const url = sender.tab?.url || msg?.url || "";
    postJSON("/meet", url ? { url } : {});
    return;
  }

  if (msg?.type === "mic-state") {
    const tabId = sender.tab?.id;
    const tabUrl = sender.tab?.url;
    if (tabId == null || !tabUrl) return;
    const key = `${tabId}:${sender.frameId ?? 0}`;
    if (msg.active) {
      activeMicFrames.set(key, {
        tabUrl,
        frameUrl: sender.url || tabUrl,
        expiresAt: Date.now() + FRAME_TTL_MS,
      });
    } else {
      activeMicFrames.delete(key);
    }
    syncChromeMic();
  }
});

function clearTab(tabId) {
  let removed = false;
  const prefix = `${tabId}:`;
  for (const key of activeMicFrames.keys()) {
    if (key.startsWith(prefix)) {
      activeMicFrames.delete(key);
      removed = true;
    }
  }
  if (removed) syncChromeMic();
}

chrome.tabs.onRemoved.addListener((tabId) => clearTab(tabId));
chrome.tabs.onUpdated.addListener((tabId, changeInfo) => {
  if (changeInfo.status === "loading") {
    clearTab(tabId);
    return;
  }
  if (changeInfo.url) {
    let updated = false;
    const prefix = `${tabId}:`;
    for (const [key, entry] of activeMicFrames) {
      if (key.startsWith(prefix)) {
        entry.tabUrl = changeInfo.url;
        updated = true;
      }
    }
    if (updated) syncChromeMic();
  }
});
