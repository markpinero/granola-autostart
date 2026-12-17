importScripts("config.js");

const ENDPOINT = "http://127.0.0.1:47615";
const FRAME_TTL_MS = 25_000;
const DYNAMIC_BRIDGE_ID = "granola-dynamic-mic-bridge";
const DYNAMIC_HOOK_ID = "granola-dynamic-mic-hook";
const STATIC_ORIGINS = new Set(["http://127.0.0.1:47615/*", "https://meet.google.com/*"]);

// key: `${tabId}:${frameId}` -> { tabUrl, frameUrl, expiresAt }
const activeMicFrames = new Map();
let syncChain = Promise.resolve();

function isAllSitesManifest() {
  const scripts = chrome.runtime.getManifest().content_scripts || [];
  return scripts.some(
    (cs) =>
      Array.isArray(cs.js) &&
      cs.js.includes("mic-hook.js") &&
      Array.isArray(cs.matches) &&
      cs.matches.includes("http://*/*") &&
      cs.matches.includes("https://*/*")
  );
}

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

async function apiRequest(method, path, payload) {
  try {
    const init = {
      method,
      headers: {
        "X-Autostart-Token": TOKEN,
      },
    };
    if (payload !== undefined) {
      init.headers["Content-Type"] = "application/json";
      init.body = JSON.stringify(payload);
    }
    const resp = await fetch(`${ENDPOINT}${path}`, init);
    const data = await resp.json().catch(() => null);
    if (!resp.ok) {
      return {
        ok: false,
        status: resp.status,
        error: data?.error || `HTTP ${resp.status}`,
      };
    }
    return { ok: true, status: resp.status, data };
  } catch {
    return { ok: false, offline: true, error: "Local granola-autostart app is not running." };
  }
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

function syncDynamicMicScripts() {
  if (isAllSitesManifest() || !chrome.scripting || !chrome.permissions) {
    return Promise.resolve();
  }
  syncChain = syncChain
    .then(async () => {
      const { origins = [] } = await chrome.permissions.getAll();
      const matches = origins.filter((origin) => !STATIC_ORIGINS.has(origin));

      try {
        await chrome.scripting.unregisterContentScripts({
          ids: [DYNAMIC_BRIDGE_ID, DYNAMIC_HOOK_ID],
        });
      } catch {
        // Not registered yet.
      }

      if (matches.length === 0) return;

      await chrome.scripting.registerContentScripts([
        {
          id: DYNAMIC_BRIDGE_ID,
          matches,
          excludeMatches: ["https://meet.google.com/*"],
          js: ["mic-bridge.js"],
          runAt: "document_start",
          allFrames: true,
          matchOriginAsFallback: true,
          persistAcrossSessions: true,
        },
        {
          id: DYNAMIC_HOOK_ID,
          matches,
          excludeMatches: ["https://meet.google.com/*"],
          js: ["mic-hook.js"],
          world: "MAIN",
          runAt: "document_start",
          allFrames: true,
          matchOriginAsFallback: true,
          persistAcrossSessions: true,
        },
      ]);
    })
    .catch(() => {});
  return syncChain;
}

async function injectMicScriptsIntoTab(tabId) {
  if (isAllSitesManifest() || !chrome.scripting || tabId == null) return;
  try {
    await chrome.scripting.executeScript({
      target: { tabId, allFrames: true },
      files: ["mic-bridge.js"],
    });
    await chrome.scripting.executeScript({
      target: { tabId, allFrames: true },
      files: ["mic-hook.js"],
      world: "MAIN",
    });
  } catch {
    // Tab may not match granted origins or may be a restricted chrome:// page.
  }
}

chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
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
    return;
  }

  if (msg?.type === "api-get-ignored") {
    const query = msg.url ? `?url=${encodeURIComponent(msg.url)}` : "";
    apiRequest("GET", `/ignored-urls${query}`).then(sendResponse);
    return true;
  }

  if (msg?.type === "api-add-ignored") {
    const query = msg.url ? `?url=${encodeURIComponent(msg.url)}` : "";
    apiRequest("POST", `/ignored-urls${query}`, { rule: msg.rule }).then(sendResponse);
    return true;
  }

  if (msg?.type === "api-remove-ignored") {
    const query = msg.url ? `?url=${encodeURIComponent(msg.url)}` : "";
    apiRequest("POST", `/ignored-urls/remove${query}`, { rule: msg.rule }).then(sendResponse);
    return true;
  }

  if (msg?.type === "sync-dynamic-scripts") {
    syncDynamicMicScripts()
      .then(() => (msg.tabId != null ? injectMicScriptsIntoTab(msg.tabId) : undefined))
      .then(() => sendResponse({ ok: true }))
      .catch(() => sendResponse({ ok: false }));
    return true;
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

chrome.runtime.onInstalled.addListener(() => {
  syncDynamicMicScripts();
});
chrome.runtime.onStartup.addListener(() => {
  syncDynamicMicScripts();
});
if (chrome.permissions?.onAdded) {
  chrome.permissions.onAdded.addListener((permissions) => {
    const addedOrigins = (permissions?.origins || []).filter((o) => !STATIC_ORIGINS.has(o));
    syncDynamicMicScripts().then(async () => {
      if (addedOrigins.length === 0) return;
      try {
        const tabs = await chrome.tabs.query({ url: addedOrigins });
        await Promise.all(tabs.map((tab) => injectMicScriptsIntoTab(tab.id)));
      } catch {
        // Ignore tabs that cannot be queried or injected.
      }
    });
  });
}
if (chrome.permissions?.onRemoved) {
  chrome.permissions.onRemoved.addListener(() => {
    syncDynamicMicScripts();
  });
}
syncDynamicMicScripts();
