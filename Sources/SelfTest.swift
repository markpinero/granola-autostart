import EventKit
import Foundation

nonisolated(unsafe) var failures = 0

func check(_ cond: Bool, _ msg: String) {
    if !cond { failures += 1; print("FAIL: \(msg)") }
}

func selfTest() -> Never {
    var t = CallTracker()
    let t0 = Date(timeIntervalSince1970: 0)
    check(!t.update(signals: [], now: t0), "idle stays idle")
    check(t.update(signals: ["zoom"], now: t0), "first signal starts")
    check(!t.update(signals: ["zoom", "mic"], now: t0 + 5), "second signal same call: no start")
    check(!t.update(signals: [], now: t0 + 60), "short gap: still in call")
    check(!t.update(signals: ["meet"], now: t0 + 100), "gap < 120s reuses note")
    check(!t.update(signals: [], now: t0 + 105), "call quiet begins")
    check(!t.update(signals: [], now: t0 + 224), "119s quiet: not ended")
    check(!t.update(signals: [], now: t0 + 226), "121s quiet: ended")
    check(t.update(signals: ["zoom"], now: t0 + 230), "next call starts new note")

    let fake = FakeSignal()
    let loop = Loop(signals: [fake])
    check(loop.tick(now: t0) == nil, "loop idle: no start")
    fake.active = true
    check(loop.tick(now: t0 + 5) == ["fake"], "loop starts once")
    check(loop.tick(now: t0 + 10) == nil, "loop no repeat while active")

    check(MicSignal.matches(bundleID: "us.zoom.xos", allowed: MicSignal.defaultAllowed), "zoom mic counts")
    check(!MicSignal.matches(bundleID: "com.granola.app", allowed: MicSignal.defaultAllowed), "granola mic ignored")
    check(!MicSignal.matches(bundleID: "com.apple.VoiceMemos", allowed: MicSignal.defaultAllowed), "voice memos ignored")
    check(MicSignal.matches(bundleID: "com.google.Chrome.helper", allowed: MicSignal.defaultAllowed), "chrome helper counts")


    let ok = "POST /meet HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Autostart-Token: abc\r\n\r\n"
    check(MeetSignal.authorized(requestHead: ok, token: "abc"), "valid token accepted")
    check(!MeetSignal.authorized(requestHead: ok.replacingOccurrences(of: "abc", with: "zzz"), token: "abc"), "bad token rejected")
    check(!MeetSignal.authorized(requestHead: "POST /meet HTTP/1.1\r\n\r\n", token: "abc"), "missing token rejected")
    check(!MeetSignal.authorized(requestHead: ok.replacingOccurrences(of: "POST", with: "GET"), token: "abc"), "GET rejected")
    check(!MeetSignal.authorized(requestHead: ok, token: ""), "empty token never authorizes")
    check(MeetSignal.authorized(requestHead: ok.replacingOccurrences(of: "/meet", with: "/chrome-mic"), token: "abc"), "/chrome-mic accepted")
    check(MeetSignal.authorized(requestHead: "GET /ignored-urls HTTP/1.1\r\nX-Autostart-Token: abc\r\n\r\n", token: "abc"), "GET /ignored-urls accepted")
    check(MeetSignal.authorized(requestHead: "GET /ignored-urls?url=https%3A%2F%2Fexample.com HTTP/1.1\r\nX-Autostart-Token: abc\r\n\r\n", token: "abc"), "GET /ignored-urls with query accepted")
    check(MeetSignal.authorized(requestHead: ok.replacingOccurrences(of: "/meet", with: "/ignored-urls"), token: "abc"), "POST /ignored-urls accepted")
    check(MeetSignal.authorized(requestHead: ok.replacingOccurrences(of: "/meet", with: "/ignored-urls/remove"), token: "abc"), "POST /ignored-urls/remove accepted")
    check(!MeetSignal.authorized(requestHead: ok.replacingOccurrences(of: "/meet", with: "/other"), token: "abc"), "unknown path rejected")

    // HTTP parsing for Meet & Chrome mic JSON payloads.
    let micBody = #"{"sources":[{"tabUrl":"http://localhost:3000/","frameUrl":"https://widget.example.com/"}]}"#
    let micReq = "POST /chrome-mic HTTP/1.1\r\nX-Autostart-Token: abc\r\nContent-Length: \(micBody.utf8.count)\r\n\r\n\(micBody)"
    let parsedReq = MeetSignal.parseHTTPRequest(Data(micReq.utf8))
    check(parsedReq?.request.path == "/chrome-mic", "http path parsed")
    check(parsedReq?.contentLength == micBody.utf8.count, "content-length parsed")
    let parsedSources = parsedReq.flatMap { MeetSignal.parseChromeMicSources(from: $0.request.body) }
    check(parsedSources == [ChromeMicSource(tabUrl: "http://localhost:3000/", frameUrl: "https://widget.example.com/")], "chrome-mic JSON parsed")
    check(MeetSignal.parseChromeMicSources(from: Data("not-json".utf8)) == nil, "malformed chrome-mic JSON rejected")
    check(MeetSignal.parseMeetURL(from: Data(#"{"url":"https://meet.google.com/abc-def"}"#.utf8)) == "https://meet.google.com/abc-def", "meet URL parsed")
    check(MeetSignal.parseMeetURL(from: Data()) == nil, "empty meet body still allowed")

    // URL ignore list: built-in localhost + tailnet defaults.
    let defaults = URLIgnoreList(customRules: [])
    check(defaults.isIgnored("http://localhost:3000/app"), "localhost ignored")
    check(defaults.isIgnored("https://LOCALHOST.:8443/"), "uppercase localhost with trailing dot ignored")
    check(defaults.isIgnored("http://app.localhost:5173/voice"), "*.localhost ignored")
    check(defaults.isIgnored("http://127.0.0.1:8080/"), "127.0.0.1 ignored")
    check(defaults.isIgnored("http://127.42.0.9:3000/"), "127.0.0.0/8 ignored")
    check(defaults.isIgnored("http://[::1]:3000/"), "::1 ignored")
    check(defaults.isIgnored("http://[0:0:0:0:0:0:0:1]:3000/"), "expanded ::1 ignored")
    check(defaults.isIgnored("http://0.0.0.0:3000/"), "0.0.0.0 ignored")
    check(defaults.isIgnored("https://macbook.tail1234.ts.net/voice"), "*.ts.net ignored")
    check(defaults.isIgnored("http://100.64.0.1:3000/"), "tailnet 100.64.0.1 ignored")
    check(defaults.isIgnored("https://100.127.255.254:8443/chat"), "tailnet 100.127.255.254 ignored")
    check(defaults.isIgnored("http://[fd7a:115c:a1e0::1]:8080/"), "tailnet IPv6 ULA ignored")
    check(defaults.isIgnored("http://mac-mini:3000/"), "MagicDNS single-label host ignored")
    check(!defaults.isIgnored("https://meet.google.com/abc-defg-hij"), "Meet allowed by default")
    check(!defaults.isIgnored("https://us05web.zoom.us/wc/123"), "Zoom web allowed by default")
    check(!defaults.isIgnored("http://100.63.255.255:8080/"), "100.63.255.255 outside CGNAT allowed")
    check(!defaults.isIgnored("http://100.128.0.1:8080/"), "100.128.0.1 outside CGNAT allowed")
    check(!defaults.isIgnored("https://not-ts.net/call"), "not-ts.net allowed")
    check(!defaults.isIgnored("https://my-localhost.com/call"), "my-localhost.com allowed")
    check(!defaults.isIgnored("http://[fe80::1]:8080/"), "non-tailnet IPv6 allowed")
    check(!defaults.isIgnored(""), "empty URL fails open")

    // URL ignore list: custom rules.
    let custom = URLIgnoreList(customRules: [
        "# comment line",
        "",
        "chatgpt.com",
        "*.internal.corp",
        "staging.example.com:8443",
        "https://example.com/voice",
        "https://notebooklm.google.com/",
        "192.168.1.0/24",
        "https://meet.google.com/test-room-123",
    ])
    check(custom.isIgnored("https://chatgpt.com/c/123"), "bare domain matches root host")
    check(custom.isIgnored("https://app.chatgpt.com/voice"), "bare domain matches subdomain")
    check(!custom.isIgnored("https://evilchatgpt.com/"), "bare domain does not match suffix collision")
    check(custom.isIgnored("https://voice.internal.corp/"), "wildcard matches subdomain")
    check(!custom.isIgnored("https://internal.corp/"), "wildcard requires subdomain")
    check(custom.isIgnored("https://staging.example.com:8443/a"), "host:port matches exact port")
    check(!custom.isIgnored("https://staging.example.com/a"), "host:port rejects other port")
    check(custom.isIgnored("https://example.com/voice"), "URL path rule matches exact path")
    check(custom.isIgnored("https://example.com/voice/room1?x=1"), "URL path rule matches child path")
    check(!custom.isIgnored("https://example.com/voiceover"), "URL path rule respects segment boundary")
    check(!custom.isIgnored("http://example.com/voice"), "explicit scheme rejects other scheme")
    check(custom.isIgnored("https://notebooklm.google.com/notebook/abc"), "root trailing slash matches whole host")
    check(custom.isIgnored("http://192.168.1.42:3000/"), "custom IPv4 CIDR matches")
    check(!custom.isIgnored("http://192.168.2.42:3000/"), "custom IPv4 CIDR excludes outside subnet")
    check(custom.isIgnored("https://meet.google.com/test-room-123?authuser=0"), "specific Meet room ignored")
    check(!custom.isIgnored("https://meet.google.com/real-call-456"), "other Meet room allowed")

    // Live file reload + addRule + removeRule.
    let tmpIgnore = (NSTemporaryDirectory() as NSString).appendingPathComponent("granola-autostart-selftest-\(UUID().uuidString)")
    let fileList = URLIgnoreList(filePath: tmpIgnore)
    check(!fileList.isIgnored("https://claude.ai/chat"), "file list before add: allowed")
    check((try? URLIgnoreList.addRule("claude.ai", to: tmpIgnore)) == true, "addRule adds new entry")
    check((try? URLIgnoreList.addRule("chatgpt.com", to: tmpIgnore)) == true, "addRule adds second entry")
    check(fileList.isIgnored("https://claude.ai/chat"), "file list reloads immediately after write")
    check(fileList.matchingDetail(for: "https://claude.ai/chat") == URLIgnoreList.Match(rule: "claude.ai", builtIn: false), "matchingDetail identifies custom rule")
    check(fileList.matchingDetail(for: "http://localhost:3000/") == URLIgnoreList.Match(rule: "localhost", builtIn: true), "matchingDetail identifies built-in rule")
    check((try? URLIgnoreList.addRule("claude.ai", to: tmpIgnore)) == false, "addRule deduplicates")
    check((try? URLIgnoreList.removeRule("claude.ai", from: tmpIgnore)) == true, "removeRule removes existing entry")
    check((try? URLIgnoreList.removeRule("claude.ai", from: tmpIgnore)) == false, "removeRule returns false when absent")
    check(!fileList.isIgnored("https://claude.ai/chat"), "file list reloads immediately after remove")
    check(fileList.isIgnored("https://chatgpt.com/"), "removeRule preserves other entries")
    let remainingFile = (try? String(contentsOfFile: tmpIgnore, encoding: .utf8)) ?? ""
    check(remainingFile.contains("# URLs where granola-autostart"), "removeRule preserves comments")
    try? FileManager.default.removeItem(atPath: tmpIgnore)

    // HTTP API routing for /ignored-urls (used by the Chrome extension popup).
    let apiList = URLIgnoreList(customRules: [])
    let authHeaders = ["x-autostart-token": "secret"]
    let unauthResp = MeetSignal.route(
        MeetSignal.HTTPRequest(method: "GET", path: "/ignored-urls", headers: [:], body: Data()),
        token: "secret", ignoreList: apiList, extensionMode: .meetOnly, onLog: { _ in }
    )
    check(unauthResp.status == "403 Forbidden", "unauthenticated /ignored-urls rejected")

    let addResp = MeetSignal.route(
        MeetSignal.HTTPRequest(method: "POST", path: "/ignored-urls?url=https%3A%2F%2Fchatgpt.com%2Fc%2F1", headers: authHeaders, body: Data(#"{"rule":"chatgpt.com"}"#.utf8)),
        token: "secret", ignoreList: apiList, extensionMode: .meetOnly, onLog: { _ in }
    )
    check(addResp.status == "200 OK", "POST /ignored-urls succeeds")
    check((addResp.jsonBody?["added"] as? Bool) == true, "POST /ignored-urls reports added=true")
    check((addResp.jsonBody?["rules"] as? [String]) == ["chatgpt.com"], "POST /ignored-urls returns updated rules")
    let addMatch = addResp.jsonBody?["match"] as? [String: Any]
    check((addMatch?["ignored"] as? Bool) == true && (addMatch?["rule"] as? String) == "chatgpt.com" && (addMatch?["builtIn"] as? Bool) == false, "POST /ignored-urls returns match detail")

    let badAddResp = MeetSignal.route(
        MeetSignal.HTTPRequest(method: "POST", path: "/ignored-urls", headers: authHeaders, body: Data(#"{"rule":"   "}"#.utf8)),
        token: "secret", ignoreList: apiList, extensionMode: .meetOnly, onLog: { _ in }
    )
    check(badAddResp.status == "400 Bad Request", "POST /ignored-urls rejects blank rule")

    let getLocalResp = MeetSignal.route(
        MeetSignal.HTTPRequest(method: "GET", path: "/ignored-urls?url=http%3A%2F%2Flocalhost%3A3000%2F", headers: authHeaders, body: Data()),
        token: "secret", ignoreList: apiList, extensionMode: .allSites, onLog: { _ in }
    )
    let localMatch = getLocalResp.jsonBody?["match"] as? [String: Any]
    check(getLocalResp.status == "200 OK" && (localMatch?["ignored"] as? Bool) == true && (localMatch?["builtIn"] as? Bool) == true, "GET /ignored-urls identifies built-in match")

    let removeResp = MeetSignal.route(
        MeetSignal.HTTPRequest(method: "POST", path: "/ignored-urls/remove?url=https%3A%2F%2Fchatgpt.com%2Fc%2F1", headers: authHeaders, body: Data(#"{"rule":"chatgpt.com"}"#.utf8)),
        token: "secret", ignoreList: apiList, extensionMode: .meetOnly, onLog: { _ in }
    )
    let removeMatch = removeResp.jsonBody?["match"] as? [String: Any]
    check(removeResp.status == "200 OK" && (removeResp.jsonBody?["removed"] as? Bool) == true, "POST /ignored-urls/remove succeeds")
    check((removeResp.jsonBody?["rules"] as? [String]) == [], "POST /ignored-urls/remove clears rule")
    check((removeMatch?["ignored"] as? Bool) == false, "POST /ignored-urls/remove updates match status")

    // Chrome mic tracker & MicSignal Chrome suppression.
    var cm = ChromeMicTracker(staleTimeout: 25, stopGracePeriod: 5)
    check(cm.suppressedURLs(now: t0, ignoreList: defaults) == nil, "idle chrome mic tracker fails open")
    cm.update(sources: [ChromeMicSource(tabUrl: "http://localhost:3000/", frameUrl: "https://widget.example.com/")], now: t0, ignoreList: defaults)
    check(cm.suppressedURLs(now: t0 + 1, ignoreList: defaults) == ["http://localhost:3000/"], "localhost tab suppresses chrome mic even with 3p iframe")
    cm.update(sources: [
        ChromeMicSource(tabUrl: "http://localhost:3000/", frameUrl: nil),
        ChromeMicSource(tabUrl: "https://meet.google.com/abc", frameUrl: nil),
    ], now: t0 + 2, ignoreList: defaults)
    check(cm.suppressedURLs(now: t0 + 3, ignoreList: defaults) == nil, "mixed localhost + Meet does not suppress")
    cm.update(sources: [ChromeMicSource(tabUrl: "https://box.tail123.ts.net/", frameUrl: nil)], now: t0 + 10, ignoreList: defaults)
    check(cm.suppressedURLs(now: t0 + 11, ignoreList: defaults) == ["https://box.tail123.ts.net/"], "tailnet tab suppresses chrome mic")
    cm.update(sources: [], now: t0 + 15, ignoreList: defaults)
    check(cm.suppressedURLs(now: t0 + 18, ignoreList: defaults) == [], "within stop grace period stays suppressed")
    check(cm.suppressedURLs(now: t0 + 21, ignoreList: defaults) == nil, "after stop grace period clears")
    cm.update(sources: [ChromeMicSource(tabUrl: "http://localhost:3000/", frameUrl: nil)], now: t0 + 30, ignoreList: defaults)
    cm.update(sources: [], now: t0 + 31, ignoreList: defaults)
    cm.update(sources: [ChromeMicSource(tabUrl: "https://discord.com/channels/1", frameUrl: nil)], now: t0 + 32, ignoreList: defaults)
    check(cm.suppressedURLs(now: t0 + 32, ignoreList: defaults) == nil, "real call during grace window immediately unsuppresses")
    cm.update(sources: [ChromeMicSource(tabUrl: "http://localhost:3000/", frameUrl: nil)], now: t0 + 50, ignoreList: defaults)
    check(cm.suppressedURLs(now: t0 + 76, ignoreList: defaults) == nil, "stale chrome mic update fails open")

    check(MicSignal.activeMatchingBundleIDs(["com.google.Chrome.helper"], allowed: MicSignal.defaultAllowed, suppressChrome: true).isEmpty, "suppressed chrome mic ignored")
    check(MicSignal.activeMatchingBundleIDs(["com.google.Chrome.helper", "us.zoom.xos"], allowed: MicSignal.defaultAllowed, suppressChrome: true) == ["us.zoom.xos"], "zoom mic still fires when chrome suppressed")
    check(MicSignal.activeMatchingBundleIDs(["com.google.Chrome.helper"], allowed: MicSignal.defaultAllowed, suppressChrome: false) == ["com.google.Chrome.helper"], "unsuppressed chrome mic fires")

    // Calendar naming: matchEvent picks the event a call most likely belongs to.
    func c(id: String, startMins: Double, endMins: Double) -> EventCandidate {
        EventCandidate(id: id, title: id, start: t0 + startMins * 60, end: t0 + endMins * 60, isAllDay: false, text: "")
    }
    check(matchEvent([], now: t0, platform: nil) == nil, "no candidates: nil")
    check(matchEvent([EventCandidate(id: "a", title: "On call", start: t0 - 86400, end: t0 + 86400, isAllDay: true, text: "")], now: t0, platform: nil) == nil, "all-day skipped")
    check(matchEvent([c(id: "b", startMins: -10, endMins: 20)], now: t0, platform: nil)?.id == "b", "overlapping event matched")
    check(matchEvent([c(id: "c", startMins: -30, endMins: -6)], now: t0, platform: nil) == nil, "ended 6 min ago: no")
    check(matchEvent([c(id: "d", startMins: -30, endMins: -4)], now: t0, platform: nil)?.id == "d", "ended 4 min ago: yes")
    check(matchEvent([c(id: "e", startMins: 14, endMins: 40)], now: t0, platform: nil)?.id == "e", "starts in 14 min: yes")
    check(matchEvent([c(id: "f", startMins: 16, endMins: 40)], now: t0, platform: nil) == nil, "starts in 16 min: no")
    let early = c(id: "g", startMins: -10, endMins: 20)
    let withLink = EventCandidate(id: "h", title: "Standup", start: t0 - 3600, end: t0 + 600, isAllDay: false, text: "https://meet.google.com/abc")
    check(matchEvent([early, withLink], now: t0, platform: "meet")?.id == "h", "meet link preferred over later start")
    check(matchEvent([early, withLink], now: t0, platform: "zoom")?.id == "g", "platform link for other platform ignored")
    check(matchEvent([c(id: "i", startMins: -10, endMins: 20), c(id: "j", startMins: -2, endMins: 20)], now: t0, platform: nil)?.id == "j", "no link: latest start wins")
    check(matchEvent([c(id: "k", startMins: -4320, endMins: 4320)], now: t0, platform: nil) == nil, "3-day timed block skipped")

    // Deep link carries the event JSON Granola titles notes from.
    check(makeDeepLink(event: nil) == deepLink, "no event: link unchanged")
    let tricky = EventCandidate(id: "x1", title: "Q3 + C++ \"planning\" ✅", start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 1800), isAllDay: false, text: "")
    let url = URL(string: makeDeepLink(event: tricky))!
    let evJSON = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "event" })?.value
    let dict = evJSON.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]
    check(dict?["summary"] as? String == "Q3 + C++ \"planning\" ✅", "title survives URL+JSON round-trip")
    check(makeDeepLink(event: tricky).contains("+") == false, "plus encoded (URLSearchParams would read it as space)")
    check(dict?["id"] as? String == "x1", "event id present")
    check((dict?["start"] as? [String: Any])?["dateTime"] as? String == "1970-01-01T00:00:00Z", "start is ISO8601")
    check(makeDeepLink(event: nil).contains("auto_transcribe=1"), "auto_transcribe kept")

    // Calendar source: EKEvent mapping (store init does not prompt).
    let ekStore = EKEventStore()
    let ev = EKEvent(eventStore: ekStore)
    ev.title = "Sync"
    ev.startDate = Date(timeIntervalSince1970: -600)
    ev.endDate = Date(timeIntervalSince1970: 600)
    check(candidate(from: ev)?.title == "Sync", "EKEvent maps to candidate")
    check(!nameable(status: .canceled, title: "Sync", declined: false), "cancelled event dropped")
    check(!nameable(status: .confirmed, title: "Sync", declined: true), "declined event dropped")
    check(!nameable(status: .confirmed, title: nil, declined: false), "untitled event dropped")

    // Extension mode defaults to meet-only, honors persisted modes, and flags invalid files.
    let tmpMode = (NSTemporaryDirectory() as NSString).appendingPathComponent("granola-autostart-mode-\(UUID().uuidString)")
    check(currentExtensionMode(path: tmpMode) == .meetOnly, "missing extension-mode defaults to meet-only")
    try? "all-sites\n".write(toFile: tmpMode, atomically: true, encoding: .utf8)
    check(currentExtensionMode(path: tmpMode) == .allSites, "all-sites extension-mode recognized")
    try? "meet-only\n".write(toFile: tmpMode, atomically: true, encoding: .utf8)
    check(currentExtensionMode(path: tmpMode) == .meetOnly, "meet-only extension-mode recognized")
    try? "   \n".write(toFile: tmpMode, atomically: true, encoding: .utf8)
    check(currentExtensionMode(path: tmpMode) == .invalid(""), "whitespace-only extension-mode flagged invalid")
    try? "bogus\n".write(toFile: tmpMode, atomically: true, encoding: .utf8)
    check(currentExtensionMode(path: tmpMode) == .invalid("bogus"), "unknown extension-mode flagged invalid")
    try? FileManager.default.removeItem(atPath: tmpMode)

    check(isMeetURL("https://meet.google.com/abc-defg-hij"), "Meet URL recognized")
    check(!isMeetURL("http://localhost:3000/"), "localhost is not a Meet URL")

    print(failures == 0 ? "selftest ok" : "selftest: \(failures) failed")
    exit(failures == 0 ? 0 : 1)
}

final class FakeSignal: Signal {
    let name = "fake"
    var active = false
    func isActive(now: Date) -> Bool { active }
}
