import Foundation

let extensionModePath = NSString(string: "~/.config/granola-autostart/extension-mode").expandingTildeInPath

func currentExtensionMode(path: String = extensionModePath) -> String {
    let raw = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    return raw == "all-sites" ? "all-sites" : "meet-only"
}

let args = CommandLine.arguments
if args.contains("--selftest") { selfTest() }

if let idx = args.firstIndex(of: "--ignore") {
    let entries = Array(args[(idx + 1)...]).filter { !$0.hasPrefix("--") }
    guard !entries.isEmpty else {
        fputs("usage: granola-autostart --ignore <url-or-pattern> [...]\n", stderr)
        exit(2)
    }
    for entry in entries {
        do {
            let added = try URLIgnoreList.addRule(entry)
            print(added ? "added: \(entry)" : "already ignored: \(entry)")
        } catch {
            fputs("error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
    print("file: \(URLIgnoreList.defaultPath)")
    if currentExtensionMode() != "all-sites" {
        print("note: Chrome extension is in meet-only mode. Run ./install.sh --all-sites and reload the extension to ignore non-Meet Chrome mic URLs.")
    }
    exit(0)
}

if args.contains("--list-ignored") {
    let list = URLIgnoreList()
    let mode = currentExtensionMode()
    print("Extension mode: \(mode)")
    if mode != "all-sites" {
        print("  (Meet URLs only; run ./install.sh --all-sites and reload the extension to ignore non-Meet Chrome mic URLs)")
    }
    print("\nBuilt-in defaults (always ignored):")
    for rule in URLIgnoreList.builtInDescriptions { print("  \(rule)") }
    print("\nCustom rules (\(URLIgnoreList.defaultPath)):")
    let custom = list.userRules
    if custom.isEmpty {
        print("  (none)")
    } else {
        for rule in custom { print("  \(rule.description)") }
    }
    exit(0)
}

if let idx = args.firstIndex(of: "--check-url") {
    guard idx + 1 < args.count else {
        fputs("usage: granola-autostart --check-url <url>\n", stderr)
        exit(2)
    }
    let url = args[idx + 1]
    let list = URLIgnoreList()
    if let rule = list.matchingRule(for: url) {
        print("ignored (\(rule)): \(url)")
        exit(0)
    } else {
        print("allowed: \(url)")
        exit(1)
    }
}

let dryRun = args.contains("--dry-run")

let tokenPath = NSString(string: "~/.config/granola-autostart/token").expandingTildeInPath
let token = ((try? String(contentsOfFile: tokenPath, encoding: .utf8)) ?? "")
    .trimmingCharacters(in: .whitespacesAndNewlines)

let ignoreList = URLIgnoreList()
var meetSignal: MeetSignal? = nil
if token.isEmpty {
    log("no token at \(tokenPath); Chrome extension disabled (run build.sh)")
} else {
    do { meetSignal = try MeetSignal(token: token, ignoreList: ignoreList) } catch { log("meet listener: \(error)") }
}

var signals: [Signal] = [
    ZoomSignal(),
    MicSignal(chromeSuppressed: { now in meetSignal?.chromeMicSuppressedURLs(now: now) }),
]
if let meetSignal { signals.append(meetSignal) }

let loop = Loop(signals: signals)
log("running\(dryRun ? " (dry run)" : "") with \(signals.map(\.name).joined(separator: ","))")
let calendar = CalendarSource()
let timer = Timer(timeInterval: 5, repeats: true) { _ in
    if let why = loop.tick(now: Date()) {
        let platform = why.contains("meet") ? "meet" : why.contains("zoom") ? "zoom" : nil
        startGranolaNote(reason: why, dryRun: dryRun, event: calendar.currentEvent(now: Date(), platform: platform))
    }
}
RunLoop.main.add(timer, forMode: .common)
RunLoop.main.run()
