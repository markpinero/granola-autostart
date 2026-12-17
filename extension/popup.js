(() => {
  const { ruleToOriginPatterns, urlToTabInfo, isStaticMeetOrigin } = globalThis.GranolaURLPatterns;

  const els = {
    modeBadge: document.getElementById("mode-badge"),
    banner: document.getElementById("banner"),
    bannerText: document.getElementById("banner-text"),
    bannerRetry: document.getElementById("banner-retry"),
    content: document.getElementById("content"),
    tabCard: document.getElementById("tab-card"),
    tabHost: document.getElementById("tab-host"),
    tabUrl: document.getElementById("tab-url"),
    tabStatus: document.getElementById("tab-status"),
    tabDetail: document.getElementById("tab-detail"),
    tabActions: document.getElementById("tab-actions"),
    addForm: document.getElementById("add-form"),
    ruleInput: document.getElementById("rule-input"),
    addBtn: document.getElementById("add-btn"),
    feedback: document.getElementById("feedback"),
    rulesCount: document.getElementById("rules-count"),
    rulesList: document.getElementById("rules-list"),
    rulesEmpty: document.getElementById("rules-empty"),
    defaultsNote: document.getElementById("defaults-note"),
    defaultsList: document.getElementById("defaults-list"),
  };

  let activeTab = null;
  let tabInfo = null;
  let daemonState = null;
  let tabHasAccess = true;
  // rule -> { status: "ok" | "needs-grant" | "needs-all-sites", origins: string[] }
  let ruleAccessMap = new Map();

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

  const allSites = isAllSitesManifest();

  function setFeedback(text, isError = false) {
    if (!text) {
      els.feedback.classList.add("hidden");
      els.feedback.textContent = "";
      els.feedback.classList.remove("is-error");
      return;
    }
    els.feedback.textContent = text;
    els.feedback.classList.toggle("is-error", isError);
    els.feedback.classList.remove("hidden");
  }

  function showBanner(text, showRetry = true) {
    els.bannerText.textContent = text;
    els.bannerRetry.classList.toggle("hidden", !showRetry);
    els.banner.classList.remove("hidden");
  }

  function hideBanner() {
    els.banner.classList.add("hidden");
    els.bannerText.textContent = "";
  }

  async function containsOrigins(origins) {
    if (!origins || origins.length === 0) return true;
    if (allSites) return true;
    const dynamic = origins.filter((o) => !isStaticMeetOrigin(o));
    if (dynamic.length === 0) return true;
    if (!chrome.permissions?.contains) return false;
    try {
      return await chrome.permissions.contains({ origins: dynamic });
    } catch {
      return false;
    }
  }

  function getDynamicOriginsForRule(rule) {
    const patterns = ruleToOriginPatterns(rule);
    if (!patterns) return null;
    return patterns.filter((o) => !isStaticMeetOrigin(o));
  }

  async function refreshPermissionsCache(rules) {
    ruleAccessMap = new Map();
    if (allSites) {
      tabHasAccess = true;
      for (const rule of rules) {
        ruleAccessMap.set(rule, { status: "ok", origins: [] });
      }
      return;
    }

    if (tabInfo) {
      if (tabInfo.isMeet) {
        tabHasAccess = true;
      } else if (tabInfo.originPattern) {
        tabHasAccess = await containsOrigins([tabInfo.originPattern]);
      } else {
        tabHasAccess = false;
      }
    }

    await Promise.all(
      rules.map(async (rule) => {
        const dynamicOrigins = getDynamicOriginsForRule(rule);
        if (dynamicOrigins === null) {
          ruleAccessMap.set(rule, { status: "needs-all-sites", origins: [] });
          return;
        }
        if (dynamicOrigins.length === 0) {
          ruleAccessMap.set(rule, { status: "ok", origins: [] });
          return;
        }
        const granted = await containsOrigins(dynamicOrigins);
        ruleAccessMap.set(rule, {
          status: granted ? "ok" : "needs-grant",
          origins: dynamicOrigins,
        });
      })
    );
  }

  function syncScriptsAndInject(tabId) {
    return chrome.runtime
      .sendMessage({ type: "sync-dynamic-scripts", tabId })
      .catch(() => {});
  }

  function requestOriginsSynchronously(origins) {
    if (allSites || !origins || origins.length === 0 || !chrome.permissions?.request) {
      return null;
    }
    try {
      return chrome.permissions.request({ origins });
    } catch {
      return null;
    }
  }

  async function handleAddRule(rawRule, { clearInput = false } = {}) {
    const rule = rawRule.trim();
    if (!rule) return;

    setFeedback("");

    // Request optional host permission synchronously within the user gesture
    // while sending the save request through the background service worker so
    // it finishes even if Chrome closes the popup to show the permission prompt.
    let originsToRequest = null;
    if (!allSites) {
      const candidateOrigins = getDynamicOriginsForRule(rule);
      if (candidateOrigins && candidateOrigins.length > 0) {
        const cached = ruleAccessMap.get(rule);
        const alreadyGranted =
          (cached && cached.status === "ok") ||
          (tabInfo && tabHasAccess && candidateOrigins.length === 1 && candidateOrigins[0] === tabInfo.originPattern);
        if (!alreadyGranted) {
          originsToRequest = candidateOrigins;
        }
      }
    }

    const permPromise = originsToRequest ? requestOriginsSynchronously(originsToRequest) : null;

    const savePromise = chrome.runtime.sendMessage({
      type: "api-add-ignored",
      rule,
      url: tabInfo?.url,
    });

    const [saveResp, permGranted] = await Promise.all([
      savePromise,
      permPromise ? permPromise.catch(() => false) : Promise.resolve(null),
    ]);

    if (!saveResp?.ok) {
      if (permGranted && originsToRequest && chrome.permissions?.remove) {
        const existingNeeded = new Set();
        for (const existing of daemonState?.rules || []) {
          const patterns = getDynamicOriginsForRule(existing);
          if (patterns) {
            for (const p of patterns) existingNeeded.add(p);
          }
        }
        const toRevoke = originsToRequest.filter((o) => !existingNeeded.has(o));
        if (toRevoke.length > 0) {
          chrome.permissions.remove({ origins: toRevoke }).catch(() => {});
        }
      }
      if (saveResp?.offline) {
        showOfflineState(saveResp);
      } else {
        setFeedback(saveResp?.error || "Could not add URL.", true);
      }
      return;
    }

    if (clearInput) els.ruleInput.value = "";
    daemonState = saveResp.data;
    if (permGranted) {
      await syncScriptsAndInject(activeTab?.id);
    }
    await refreshPermissionsCache(daemonState.rules || []);
    render();

    if (permGranted === true) {
      setFeedback("Disabled. Reload open tabs on this site if the mic is already active.");
    } else if (permGranted === false) {
      setFeedback("Saved rule. Grant site access to suppress Chrome mic here.");
    } else if (!allSites && getDynamicOriginsForRule(rule) === null) {
      setFeedback("Saved rule. IP ranges and wildcards require ./install.sh --all-sites.");
    } else if (saveResp.data?.added === false) {
      setFeedback("Already disabled.");
    } else {
      setFeedback("Disabled.");
    }
  }

  async function handleRemoveRule(rule) {
    setFeedback("");
    const resp = await chrome.runtime.sendMessage({
      type: "api-remove-ignored",
      rule,
      url: tabInfo?.url,
    });
    if (!resp?.ok) {
      if (resp?.offline) {
        showOfflineState(resp);
      } else {
        setFeedback(resp?.error || "Could not remove rule.", true);
      }
      return;
    }

    daemonState = resp.data;

    if (!allSites && chrome.permissions?.remove) {
      const removedOrigins = getDynamicOriginsForRule(rule);
      if (removedOrigins && removedOrigins.length > 0) {
        const stillNeeded = new Set();
        for (const remaining of daemonState.rules || []) {
          const patterns = getDynamicOriginsForRule(remaining);
          if (patterns) {
            for (const p of patterns) stillNeeded.add(p);
          }
        }
        const toRevoke = removedOrigins.filter((o) => !stillNeeded.has(o));
        if (toRevoke.length > 0) {
          await chrome.permissions.remove({ origins: toRevoke }).catch(() => {});
        }
      }
    }

    await refreshPermissionsCache(daemonState.rules || []);
    render();
    setFeedback("Re-enabled.");
  }

  async function handleGrantOrigins(origins) {
    const permPromise = requestOriginsSynchronously(origins);
    if (!permPromise) return;
    const granted = await permPromise.catch(() => false);
    if (granted) {
      await syncScriptsAndInject(activeTab?.id);
      await refreshPermissionsCache(daemonState?.rules || []);
      render();
      setFeedback("Site access granted. Reload open tabs if the mic is already active.");
    }
  }

  function showOfflineState(resp) {
    els.modeBadge.textContent = "Offline";
    els.modeBadge.className = "badge badge-err";
    els.content.classList.add("hidden");
    if (resp?.status === 403) {
      showBanner("Token mismatch. Run ./build.sh and reload this extension.", true);
    } else {
      showBanner("granola-autostart is not running locally.", true);
    }
  }

  function renderHeader() {
    els.modeBadge.textContent = allSites ? "All sites" : "Meet only";
    els.modeBadge.className = allSites ? "badge badge-ok" : "badge badge-neutral";
  }

  function renderTabCard() {
    if (!tabInfo) {
      els.tabCard.classList.add("hidden");
      return;
    }

    els.tabCard.classList.remove("hidden");
    els.tabHost.textContent = tabInfo.hostWithPort;
    els.tabHost.title = tabInfo.hostWithPort;
    els.tabUrl.textContent = tabInfo.url;
    els.tabUrl.title = tabInfo.url;

    const match = daemonState?.match;
    const isIgnored = Boolean(match?.ignored);
    els.tabActions.textContent = "";

    if (isIgnored) {
      const ruleLabel = match.builtIn ? `Default: ${match.rule}` : `Matched: ${match.rule}`;
      if (!allSites && !tabHasAccess) {
        els.tabStatus.textContent = "Needs access";
        els.tabStatus.className = "status-pill badge-warn";
        els.tabDetail.textContent = `${ruleLabel}. Grant site access so Chrome mic is suppressed here.`;
        els.tabDetail.classList.remove("hidden");

        if (tabInfo.originPattern) {
          const grantBtn = document.createElement("button");
          grantBtn.type = "button";
          grantBtn.className = "btn btn-warn";
          grantBtn.textContent = `Allow on ${tabInfo.hostname}`;
          grantBtn.addEventListener("click", () => handleGrantOrigins([tabInfo.originPattern]));
          els.tabActions.appendChild(grantBtn);
        }
      } else {
        els.tabStatus.textContent = "Disabled";
        els.tabStatus.className = "status-pill badge-neutral";
        els.tabDetail.textContent = ruleLabel;
        els.tabDetail.classList.remove("hidden");
      }

      if (!match.builtIn) {
        const enableBtn = document.createElement("button");
        enableBtn.type = "button";
        enableBtn.className = "btn btn-secondary";
        enableBtn.textContent = "Re-enable";
        enableBtn.addEventListener("click", () => handleRemoveRule(match.rule));
        els.tabActions.appendChild(enableBtn);
      }
      return;
    }

    els.tabStatus.textContent = "Active";
    els.tabStatus.className = "status-pill badge-ok";
    els.tabDetail.classList.add("hidden");
    els.tabDetail.textContent = "";

    if (tabInfo.isMeet && tabInfo.pageRule) {
      const pageBtn = document.createElement("button");
      pageBtn.type = "button";
      pageBtn.className = "btn btn-primary";
      pageBtn.textContent = "Disable this URL";
      pageBtn.title = tabInfo.pageRule;
      pageBtn.addEventListener("click", () => handleAddRule(tabInfo.pageRule));
      els.tabActions.appendChild(pageBtn);

      const siteBtn = document.createElement("button");
      siteBtn.type = "button";
      siteBtn.className = "btn btn-secondary";
      siteBtn.textContent = "Disable all Meet";
      siteBtn.title = tabInfo.siteRule;
      siteBtn.addEventListener("click", () => handleAddRule(tabInfo.siteRule));
      els.tabActions.appendChild(siteBtn);
    } else {
      const siteBtn = document.createElement("button");
      siteBtn.type = "button";
      siteBtn.className = "btn btn-primary";
      siteBtn.textContent = `Disable ${tabInfo.siteRule}`;
      siteBtn.title = tabInfo.siteRule;
      siteBtn.addEventListener("click", () => handleAddRule(tabInfo.siteRule));
      els.tabActions.appendChild(siteBtn);

      if (tabInfo.pageRule) {
        const pageBtn = document.createElement("button");
        pageBtn.type = "button";
        pageBtn.className = "btn btn-secondary";
        pageBtn.textContent = "This URL only";
        pageBtn.title = tabInfo.pageRule;
        pageBtn.addEventListener("click", () => handleAddRule(tabInfo.pageRule));
        els.tabActions.appendChild(pageBtn);
      }
    }
  }

  function renderRulesList() {
    const rules = daemonState?.rules || [];
    els.rulesCount.textContent = String(rules.length);
    els.rulesList.textContent = "";
    els.rulesEmpty.classList.toggle("hidden", rules.length > 0);

    for (const rule of rules) {
      const li = document.createElement("li");
      li.className = "rule-row";

      const span = document.createElement("span");
      span.className = "rule-text";
      span.textContent = rule;
      span.title = rule;
      li.appendChild(span);

      const access = ruleAccessMap.get(rule);
      if (!allSites && access?.status === "needs-grant") {
        const grantBtn = document.createElement("button");
        grantBtn.type = "button";
        grantBtn.className = "btn btn-warn btn-sm";
        grantBtn.textContent = "Grant";
        grantBtn.title = "Grant Chrome site access so mic usage on this URL is suppressed";
        grantBtn.addEventListener("click", () => handleGrantOrigins(access.origins));
        li.appendChild(grantBtn);
      } else if (!allSites && access?.status === "needs-all-sites") {
        const note = document.createElement("span");
        note.className = "badge badge-warn";
        note.textContent = "All-sites";
        note.title = "Run ./install.sh --all-sites for IP range or wildcard mic suppression";
        li.appendChild(note);
      }

      const removeBtn = document.createElement("button");
      removeBtn.type = "button";
      removeBtn.className = "rule-remove";
      removeBtn.textContent = "×";
      removeBtn.title = `Remove ${rule}`;
      removeBtn.setAttribute("aria-label", `Remove ${rule}`);
      removeBtn.addEventListener("click", () => handleRemoveRule(rule));
      li.appendChild(removeBtn);

      els.rulesList.appendChild(li);
    }
  }

  function renderDefaults() {
    const builtIn = daemonState?.builtIn || [];
    els.defaultsNote.textContent = allSites
      ? "Always ignored for Chrome mic auto-start:"
      : "Ignored automatically in all-sites mode (./install.sh --all-sites), or on sites you grant access to:";
    els.defaultsList.textContent = "";
    for (const item of builtIn) {
      const li = document.createElement("li");
      li.className = "default-chip";
      li.textContent = item;
      els.defaultsList.appendChild(li);
    }
  }

  function render() {
    hideBanner();
    els.content.classList.remove("hidden");
    renderHeader();
    renderTabCard();
    renderRulesList();
    renderDefaults();
  }

  async function init() {
    hideBanner();
    setFeedback("");
    try {
      const tabs = await chrome.tabs.query({ active: true, currentWindow: true });
      activeTab = tabs[0] || null;
      tabInfo = urlToTabInfo(activeTab?.url || "");
    } catch {
      activeTab = null;
      tabInfo = null;
    }

    const resp = await chrome.runtime
      .sendMessage({ type: "api-get-ignored", url: tabInfo?.url })
      .catch(() => ({ ok: false, offline: true }));

    if (!resp?.ok) {
      showOfflineState(resp);
      return;
    }

    daemonState = resp.data;
    await refreshPermissionsCache(daemonState.rules || []);
    render();
  }

  els.addForm.addEventListener("submit", async (ev) => {
    ev.preventDefault();
    const raw = els.ruleInput.value.trim();
    if (!raw) return;
    await handleAddRule(raw, { clearInput: true });
  });

  els.bannerRetry.addEventListener("click", () => {
    init();
  });

  init();
})();
