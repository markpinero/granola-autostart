(function (root) {
  function isIPv4(host) {
    const parts = host.split(".");
    if (parts.length !== 4) return false;
    return parts.every((p) => /^\d{1,3}$/.test(p) && Number(p) >= 0 && Number(p) <= 255);
  }

  function isIPv6(host) {
    const bare = host.startsWith("[") && host.endsWith("]") ? host.slice(1, -1) : host;
    return bare.includes(":") && /^[0-9a-f:.]+$/i.test(bare);
  }

  /**
   * Converts a granola-autostart URL ignore rule into Chrome host match pattern(s)
   * suitable for chrome.permissions and chrome.scripting, or null if Chrome match
   * patterns cannot represent the rule (e.g. IP CIDRs, IPv6, or mid-host wildcards).
   */
  function ruleToOriginPatterns(rawRule) {
    if (typeof rawRule !== "string") return null;
    const raw = rawRule.trim();
    if (!raw || raw.startsWith("#")) return null;

    if (!raw.includes("://")) {
      const slashIdx = raw.indexOf("/");
      if (slashIdx !== -1) {
        const maybeIP = raw.slice(0, slashIdx);
        const maybePrefix = raw.slice(slashIdx + 1);
        if (/^\d+$/.test(maybePrefix) && (isIPv4(maybeIP) || isIPv6(maybeIP))) {
          return null;
        }
      }
      if (isIPv6(raw)) return null;
    }

    let scheme = null;
    let rest = raw;
    const schemeIdx = rest.indexOf("://");
    if (schemeIdx !== -1) {
      scheme = rest.slice(0, schemeIdx).toLowerCase();
      if (scheme !== "http" && scheme !== "https") return null;
      rest = rest.slice(schemeIdx + 3);
    }

    const qIdx = rest.search(/[?#]/);
    if (qIdx !== -1) rest = rest.slice(0, qIdx);

    const slashIdx = rest.indexOf("/");
    const authority = slashIdx === -1 ? rest : rest.slice(0, slashIdx);
    if (!authority || /\s/.test(authority)) return null;

    if (authority.startsWith("[")) return null;

    let host = authority.toLowerCase();
    const firstColon = host.indexOf(":");
    const lastColon = host.lastIndexOf(":");
    if (firstColon !== -1 && firstColon === lastColon) {
      const portStr = host.slice(lastColon + 1);
      if (/^\d+$/.test(portStr)) {
        const portNum = Number(portStr);
        if (portNum < 1 || portNum > 65535) return null;
        host = host.slice(0, lastColon);
      } else {
        return null;
      }
    } else if (firstColon !== -1) {
      return null;
    }

    host = host.replace(/\.+$/, "");
    if (!host || host === "*") return null;

    const schemePrefix = scheme || "*";

    if (host.startsWith("*.")) {
      const base = host.slice(2);
      if (!base || base.includes("*")) return null;
      return [`${schemePrefix}://*.${base}/*`];
    }

    if (host.includes("*")) return null;

    if (isIPv4(host)) {
      return [`${schemePrefix}://${host}/*`];
    }

    if (!scheme) {
      if (!host.includes(".")) {
        return host === "localhost"
          ? ["*://localhost/*", "*://*.localhost/*"]
          : [`*://${host}/*`];
      }
      return [`*://*.${host}/*`];
    }

    return [`${scheme}://${host}/*`];
  }

  /**
   * Builds display metadata and suggested disable rules for an active Chrome tab URL.
   */
  function urlToTabInfo(rawUrl) {
    if (typeof rawUrl !== "string" || !rawUrl) return null;
    let parsed;
    try {
      parsed = new URL(rawUrl);
    } catch {
      return null;
    }
    if (parsed.protocol !== "http:" && parsed.protocol !== "https:") return null;

    const scheme = parsed.protocol.slice(0, -1).toLowerCase();
    const hostname = parsed.hostname.toLowerCase().replace(/\.+$/, "");
    if (!hostname) return null;

    const port = parsed.port;
    const hostWithPort = port ? `${hostname}:${port}` : hostname;
    const isMeet = scheme === "https" && hostname === "meet.google.com" && !port;
    const cleanPath = parsed.pathname.replace(/\/+$/, "");
    const pageRule = cleanPath ? `${scheme}://${hostWithPort}${cleanPath}` : null;

    let siteRule;
    if (isMeet) {
      siteRule = "https://meet.google.com";
    } else if (hostname.startsWith("[")) {
      siteRule = port ? `${scheme}://${hostWithPort}` : hostname;
    } else {
      siteRule = hostWithPort;
    }

    const originPattern = hostname.startsWith("[") ? null : `${scheme}://${hostname}/*`;

    return {
      url: rawUrl,
      scheme,
      hostname,
      hostWithPort,
      isMeet,
      siteRule,
      pageRule,
      originPattern,
    };
  }

  function isStaticMeetOrigin(pattern) {
    return pattern === "https://meet.google.com/*";
  }

  const api = {
    isIPv4,
    isIPv6,
    ruleToOriginPatterns,
    urlToTabInfo,
    isStaticMeetOrigin,
  };

  if (typeof module !== "undefined" && module.exports) {
    module.exports = api;
  }
  root.GranolaURLPatterns = api;
})(typeof globalThis !== "undefined" ? globalThis : self);
