import Foundation

let extensionModePath = NSString(string: "~/.config/granola-autostart/extension-mode").expandingTildeInPath

enum ExtensionMode: Equatable {
    case meetOnly
    case allSites
    case invalid(String)

    var label: String {
        switch self {
        case .meetOnly: return "meet-only"
        case .allSites: return "all-sites"
        case .invalid(let raw): return "invalid ('\(raw)')"
        }
    }
}

func currentExtensionMode(path: String = extensionModePath) -> ExtensionMode {
    guard FileManager.default.fileExists(atPath: path) else { return .meetOnly }
    let raw = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    switch raw {
    case "meet-only": return .meetOnly
    case "all-sites": return .allSites
    default: return .invalid(raw)
    }
}

func isMeetURL(_ raw: String) -> Bool {
    guard let url = URL(string: raw),
          url.scheme?.lowercased() == "https",
          url.host?.lowercased() == "meet.google.com" else { return false }
    return true
}

func printModeHint(for mode: ExtensionMode) {
    switch mode {
    case .allSites:
        break
    case .meetOnly:
        print("note: Chrome extension is in meet-only mode. Run install.sh --all-sites from the granola-autostart repo, then reload the extension and open tabs to ignore non-Meet Chrome mic URLs.")
    case .invalid(let raw):
        print("warning: invalid extension mode '\(raw)' in \(extensionModePath). Fix with install.sh --meet-only or install.sh --all-sites from the granola-autostart repo.")
    }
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
    printModeHint(for: currentExtensionMode())
    exit(0)
}

if let idx = args.firstIndex(of: "--unignore") {
    let entries = Array(args[(idx + 1)...]).filter { !$0.hasPrefix("--") }
    guard !entries.isEmpty else {
        fputs("usage: granola-autostart --unignore <url-or-pattern> [...]\n", stderr)
        exit(2)
    }
    for entry in entries {
        do {
            let removed = try URLIgnoreList.removeRule(entry)
            print(removed ? "removed: \(entry)" : "not ignored: \(entry)")
        } catch {
            fputs("error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
    print("file: \(URLIgnoreList.defaultPath)")
    exit(0)
}

if args.contains("--list-ignored") {
    let list = URLIgnoreList()
    let mode = currentExtensionMode()
    print("Extension mode: \(mode.label)")
    printModeHint(for: mode)
    let defaultsHeader = mode == .allSites
        ? "\nBuilt-in defaults (always ignored):"
        : "\nBuilt-in defaults (active only in all-sites mode):"
    print(defaultsHeader)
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
        let mode = currentExtensionMode()
        if mode != .allSites && !isMeetURL(url) {
            printModeHint(for: mode)
        }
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
