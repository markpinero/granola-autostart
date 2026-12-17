(() => {
  if (globalThis.__granolaAutostartMicBridgeInstalled) return;
  globalThis.__granolaAutostartMicBridgeInstalled = true;

  const EVENT_NAME = "__granola_autostart_mic__";
  const PING_EVENT = "__granola_autostart_mic_ping__";
  let active = false;
  let heartbeat = null;

  function stopHeartbeat() {
    if (heartbeat) {
      clearInterval(heartbeat);
      heartbeat = null;
    }
  }

  function send(isActive) {
    try {
      const p = chrome.runtime.sendMessage({ type: "mic-state", active: isActive });
      if (p && typeof p.catch === "function") p.catch(() => {});
    } catch {
      // Extension was reloaded while this tab was open.
      active = false;
      stopHeartbeat();
    }
  }

  function setActive(next) {
    if (next === active) return;
    active = next;
    send(active);
    if (active) {
      if (!heartbeat) {
        heartbeat = setInterval(() => {
          document.dispatchEvent(new Event(PING_EVENT));
          if (active) send(true);
        }, 5000);
      }
    } else {
      stopHeartbeat();
    }
  }

  document.addEventListener(EVENT_NAME, (ev) => {
    setActive(ev.detail === "1");
  });

  window.addEventListener("pagehide", () => {
    if (active) setActive(false);
  });
})();
