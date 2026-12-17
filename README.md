# granola-autostart

Starts a Granola transcription automatically when you're on a call, including when you join muted (Zoom, and Meet in Chrome). Nothing is posted to the meeting.

A background app checks three things every 5 seconds:

| Trigger | Fires when |
| --- | --- |
| zoom | Zoom's in-meeting helper (`CptHost`) is running |
| meet | The bundled Chrome extension sees Meet's leave-call button |
| mic | Zoom, Chrome, Teams, Slack or FaceTime is using the mic (Granola itself is ignored) |

The first trigger opens `granola://new-document?creation_source=autostart&auto_transcribe=1`. Later triggers are ignored until every trigger has been quiet for 2 minutes, which ends the call. Calls closer together than that share one note.

If the calendar (System Settings → Internet Accounts) has an event overlapping the call, the note is titled after it; rejoining the same event reuses the note. No match → untitled note as before.

That deep link is undocumented (found in Granola 7.700.0). If a Granola update breaks it, the log will still show `start` lines but no note appears.

## Install

```bash
./install.sh
```

Then load (or reload) the Chrome extension: `chrome://extensions` → Developer mode → **Load unpacked** → this repo's `extension/` folder. Reload any already-open Google Meet or browser tabs so they pick up the updated content scripts.

By default, the Chrome extension only runs on `https://meet.google.com/*` (`meet-only` mode).

### Upgrading from an older version

- If you had uncommitted local edits in `extension/manifest.json`, discard them first (`git checkout -- extension/manifest.json`) before running `git pull`.
- Run `./install.sh` right after `git pull` so `extension/manifest.json` is regenerated before Chrome restarts.
- If you previously relied on ignored non-Meet Chrome URLs (`localhost`, tailnet, or custom rules), run `./install.sh --all-sites`, reload the extension in `chrome://extensions`, and reload open tabs.

## Ignored URLs (disable specific sites or URLs)

Click the **Granola Auto-start** icon in Chrome's toolbar to disable the current site or URL, add custom patterns, or re-enable previously disabled URLs. Rules added in the extension sync directly with `~/.config/granola-autostart/ignored-urls`.

In default `meet-only` mode, disabling a non-Meet site from the popup prompts Chrome for permission on just that site so its mic usage is suppressed without enabling blanket access. To also suppress built-in `localhost` (`localhost`, `*.localhost`, `127.0.0.0/8`, `::1`, `0.0.0.0`), tailnet (`*.ts.net`, `100.64.0.0/10`, `fd7a:115c:a1e0::/48`, and bare single-label MagicDNS hostnames like `http://mybox:3000`), or IP CIDR ranges automatically across all sites, opt in to `all-sites` mode:

```bash
./install.sh --all-sites
```

Then reload the extension in `chrome://extensions` and reload open browser tabs. Switch back at any time with `./install.sh --meet-only`, then reload the extension and open tabs.

Your mode is saved in `~/.config/granola-autostart/extension-mode`, and `extension/manifest.json` is generated on build, so future `git pull && ./install.sh` runs keep your choice cleanly.

You can also edit `~/.config/granola-autostart/ignored-urls` directly (one per line, `#` for comments — reloads automatically, no restart needed) or use the CLI:

```bash
granola-autostart --ignore chatgpt.com https://example.com/voice "*.internal.corp"
granola-autostart --unignore chatgpt.com
granola-autostart --list-ignored
granola-autostart --check-url https://mybox.tail1234.ts.net/app
```

Supported patterns: bare domains (`chatgpt.com`, matches subdomains too), wildcards (`*.internal.corp`), host with port (`myserver.local:3000`), URL/path prefixes (`https://example.com/voice`), and IPv4/IPv6 CIDRs (`192.168.1.0/24`). Real calls in another tab or app (Zoom, Slack, Meet, etc.) still trigger normally even while an ignored tab is open.

## Check what happened

```bash
tail -f ~/Library/Logs/granola-autostart.log
```

Each line names the triggers behind a start, e.g. `start meet,mic`.

Try it without opening Granola: `./build.sh && ./build/granola-autostart --dry-run`. Run the self-test with `./build/granola-autostart --selftest`.

Not covered: muted Teams, Slack huddles or FaceTime (only caught once your mic is on), Meet in browsers other than Chrome, and phone dial-ins.

## Uninstall

```bash
./uninstall.sh
```
