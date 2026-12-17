import Darwin
import Foundation

/// Parsed URL fields used for ignore-list matching.
struct ParsedURL: Equatable {
    let scheme: String
    let host: String
    let port: Int?
    let path: String

    init?(string raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let comps = URLComponents(string: trimmed),
              let rawScheme = comps.scheme?.lowercased(), !rawScheme.isEmpty,
              var rawHost = comps.host?.lowercased(), !rawHost.isEmpty else {
            return nil
        }
        if rawHost.hasPrefix("[") && rawHost.hasSuffix("]") {
            rawHost = String(rawHost.dropFirst().dropLast())
        }
        while rawHost.hasSuffix(".") { rawHost.removeLast() }
        guard !rawHost.isEmpty else { return nil }

        self.scheme = rawScheme
        self.host = rawHost
        self.port = comps.port ?? Self.defaultPort(for: rawScheme)
        self.path = comps.path.isEmpty ? "/" : comps.path
    }

    static func defaultPort(for scheme: String) -> Int? {
        switch scheme {
        case "http": return 80
        case "https": return 443
        default: return nil
        }
    }
}

/// A single URL ignore pattern (domain, wildcard, URL prefix, or IPv4/IPv6 CIDR).
enum URLIgnoreRule: Equatable {
    case ipv4CIDR(network: UInt32, prefix: Int, raw: String)
    case ipv6CIDR(network: [UInt8], prefix: Int, raw: String)
    case url(scheme: String?, host: String, matchSubdomains: Bool, port: Int?, pathPrefix: String?, raw: String)

    var description: String {
        switch self {
        case .ipv4CIDR(_, _, let raw), .ipv6CIDR(_, _, let raw), .url(_, _, _, _, _, let raw):
            return raw
        }
    }

    static func parse(_ line: String) -> URLIgnoreRule? {
        let raw = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.hasPrefix("#") else { return nil }

        // Check IPv4/IPv6 CIDR or bare IPv6 literal first.
        if !raw.contains("://") {
            if let slash = raw.firstIndex(of: "/") {
                let ipPart = String(raw[..<slash])
                let prefixPart = String(raw[raw.index(after: slash)...])
                if let prefix = Int(prefixPart) {
                    if let v4 = parseIPv4(ipPart), (0...32).contains(prefix) {
                        return .ipv4CIDR(network: v4, prefix: prefix, raw: raw)
                    }
                    if let v6 = parseIPv6(ipPart), (0...128).contains(prefix) {
                        return .ipv6CIDR(network: v6, prefix: prefix, raw: raw)
                    }
                }
            }
            let unbracketed = raw.hasPrefix("[") && raw.hasSuffix("]") ? String(raw.dropFirst().dropLast()) : raw
            if let v6 = parseIPv6(unbracketed) {
                return .ipv6CIDR(network: v6, prefix: 128, raw: raw)
            }
        }

        // Parse optional scheme://authority/path
        var scheme: String? = nil
        var rest = raw
        if let range = rest.range(of: "://") {
            scheme = String(rest[..<range.lowerBound]).lowercased()
            rest = String(rest[range.upperBound...])
        }

        // Strip query / fragment
        if let q = rest.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            rest = String(rest[..<q])
        }

        let authority: String
        let pathPart: String
        if let slash = rest.firstIndex(of: "/") {
            authority = String(rest[..<slash])
            pathPart = String(rest[slash...])
        } else {
            authority = rest
            pathPart = ""
        }

        guard !authority.isEmpty else { return nil }

        var host: String
        var port: Int? = nil
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            host = String(authority[authority.index(after: authority.startIndex)..<close]).lowercased()
            let after = authority[authority.index(after: close)...]
            if after.hasPrefix(":") {
                guard let p = Int(after.dropFirst()), (1...65535).contains(p) else { return nil }
                port = p
            } else if !after.isEmpty {
                return nil
            }
        } else if let colon = authority.lastIndex(of: ":"),
                  authority.firstIndex(of: ":") == colon,
                  let p = Int(authority[authority.index(after: colon)...]),
                  (1...65535).contains(p) {
            host = String(authority[..<colon]).lowercased()
            port = p
        } else {
            host = authority.lowercased()
        }

        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return nil }

        var pathPrefix: String? = nil
        if !pathPart.isEmpty && pathPart != "/" {
            var p = pathPart
            while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
            pathPrefix = p
        }

        let isIP = parseIPv4(host) != nil || parseIPv6(host) != nil
        let matchSubdomains = (scheme == nil) && !host.contains("*") && !isIP
        return .url(scheme: scheme, host: host, matchSubdomains: matchSubdomains, port: port, pathPrefix: pathPrefix, raw: raw)
    }

    func matches(_ url: ParsedURL) -> Bool {
        switch self {
        case .ipv4CIDR(let network, let prefix, _):
            guard let ip = Self.parseIPv4(url.host) else { return false }
            let mask: UInt32 = prefix == 0 ? 0 : (~UInt32(0) << (32 - prefix))
            return (ip & mask) == (network & mask)

        case .ipv6CIDR(let network, let prefix, _):
            guard let ip = Self.parseIPv6(url.host) else { return false }
            let fullBytes = prefix / 8
            for i in 0..<fullBytes where ip[i] != network[i] { return false }
            let rem = prefix % 8
            if rem > 0 {
                let mask = UInt8(0xFF) << (8 - rem)
                if (ip[fullBytes] & mask) != (network[fullBytes] & mask) { return false }
            }
            return true

        case .url(let scheme, let hostPattern, let matchSubdomains, let port, let pathPrefix, _):
            if let scheme, url.scheme != scheme { return false }
            if let port, url.port != port { return false }

            if hostPattern.hasPrefix("*.") && !hostPattern.dropFirst(2).contains("*") {
                let suffix = String(hostPattern.dropFirst()) // ".example.com"
                guard url.host.hasSuffix(suffix) && url.host.count > suffix.count else { return false }
            } else if hostPattern.contains("*") {
                guard Self.globMatch(pattern: hostPattern, text: url.host) else { return false }
            } else if matchSubdomains {
                guard url.host == hostPattern || url.host.hasSuffix(".\(hostPattern)") else { return false }
            } else {
                // Handle canonical IPv6 equality (e.g. ::1 vs 0:0:0:0:0:0:0:1)
                if let ruleV6 = Self.parseIPv6(hostPattern), let urlV6 = Self.parseIPv6(url.host) {
                    guard ruleV6 == urlV6 else { return false }
                } else {
                    guard url.host == hostPattern else { return false }
                }
            }

            if let prefix = pathPrefix {
                if prefix.contains("*") {
                    return Self.globMatch(pattern: prefix, text: url.path)
                }
                return url.path == prefix || url.path.hasPrefix(prefix + "/")
            }
            return true
        }
    }

    static func parseIPv4(_ s: String) -> UInt32? {
        var addr = in_addr()
        guard inet_pton(AF_INET, s, &addr) == 1 else { return nil }
        return UInt32(bigEndian: addr.s_addr)
    }

    static func parseIPv6(_ s: String) -> [UInt8]? {
        var addr = in6_addr()
        guard inet_pton(AF_INET6, s, &addr) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    static func globMatch(pattern: String, text: String) -> Bool {
        let p = Array(pattern)
        let t = Array(text)
        var pi = 0, ti = 0, starIdx = -1, matchIdx = 0
        while ti < t.count {
            if pi < p.count && p[pi] == t[ti] {
                pi += 1; ti += 1
            } else if pi < p.count && p[pi] == "*" {
                starIdx = pi; matchIdx = ti; pi += 1
            } else if starIdx != -1 {
                pi = starIdx + 1; matchIdx += 1; ti = matchIdx
            } else {
                return false
            }
        }
        while pi < p.count && p[pi] == "*" { pi += 1 }
        return pi == p.count
    }
}

/// Checks URLs against built-in localhost/tailnet exclusions plus user-configured rules.
final class URLIgnoreList {
    static let defaultPath = NSString(string: "~/.config/granola-autostart/ignored-urls").expandingTildeInPath

    static let builtInDescriptions = [
        "localhost", "*.localhost", "127.0.0.0/8", "::1", "0.0.0.0",
        "*.ts.net", "100.64.0.0/10", "fd7a:115c:a1e0::/48", "<single-label host>",
    ]

    private static let builtInRules: [URLIgnoreRule] = [
        "localhost", "*.localhost", "127.0.0.0/8", "::1", "0.0.0.0",
        "*.ts.net", "100.64.0.0/10", "fd7a:115c:a1e0::/48",
    ].compactMap(URLIgnoreRule.parse)

    static let defaultFileTemplate = """
    # URLs where granola-autostart will not initialize Granola (one per line).
    # Changes take effect immediately; no restart needed.
    #
    # Always ignored by default:
    #   localhost, *.localhost, 127.0.0.0/8, ::1, 0.0.0.0
    #   *.ts.net, 100.64.0.0/10, fd7a:115c:a1e0::/48, bare MagicDNS hostnames (e.g. http://mybox:3000)
    #
    # Examples:
    #   chatgpt.com
    #   *.internal.example.com
    #   https://example.com/voice
    #   192.168.1.0/24
    """

    private struct FileStamp: Equatable {
        let sec: Int
        let nsec: Int
        let size: Int64
        let ino: UInt64
    }

    let filePath: String?
    private var staticRules: [URLIgnoreRule]
    private var cachedStamp: FileStamp?
    private var cachedFileRules: [URLIgnoreRule] = []

    /// File-backed ignore list that automatically reloads when the file changes.
    init(filePath: String = URLIgnoreList.defaultPath) {
        self.filePath = filePath
        self.staticRules = []
        reloadIfNeeded()
    }

    /// In-memory ignore list (useful for tests).
    init(customRules: [String]) {
        self.filePath = nil
        self.staticRules = customRules.compactMap(URLIgnoreRule.parse)
    }

    var userRules: [URLIgnoreRule] {
        reloadIfNeeded()
        return filePath != nil ? cachedFileRules : staticRules
    }

    struct Match: Equatable {
        let rule: String
        let builtIn: Bool
    }

    func isIgnored(_ rawURL: String) -> Bool {
        matchingDetail(for: rawURL) != nil
    }

    /// Returns the matching rule and whether it is a built-in default, or nil if not ignored.
    func matchingDetail(for rawURL: String) -> Match? {
        guard let parsed = ParsedURL(string: rawURL) else { return nil }
        for rule in Self.builtInRules where rule.matches(parsed) {
            return Match(rule: rule.description, builtIn: true)
        }
        // Bare single-label hostnames (e.g. http://mac-mini:3000 via Tailscale MagicDNS)
        if !parsed.host.contains(".") && !parsed.host.contains(":") {
            return Match(rule: "<single-label host>", builtIn: true)
        }
        for rule in userRules where rule.matches(parsed) {
            return Match(rule: rule.description, builtIn: false)
        }
        return nil
    }

    /// Returns a human-readable label of the matching rule, or nil if not ignored.
    func matchingRule(for rawURL: String) -> String? {
        guard let match = matchingDetail(for: rawURL) else { return nil }
        return match.builtIn ? "built-in:\(match.rule)" : match.rule
    }

    private func reloadIfNeeded() {
        guard let filePath else { return }
        var st = stat()
        guard stat(filePath, &st) == 0 else {
            cachedStamp = nil
            cachedFileRules = []
            return
        }
        let stamp = FileStamp(
            sec: st.st_mtimespec.tv_sec,
            nsec: st.st_mtimespec.tv_nsec,
            size: st.st_size,
            ino: st.st_ino
        )
        if cachedStamp == stamp { return }
        cachedStamp = stamp
        let contents = (try? String(contentsOfFile: filePath, encoding: .utf8)) ?? ""
        cachedFileRules = contents.split(whereSeparator: \.isNewline).compactMap { URLIgnoreRule.parse(String($0)) }
    }

    /// Appends a rule to the user's ignored-urls file (creating it with the template if missing).
    /// Returns true if added, false if already present.
    @discardableResult
    static func addRule(_ raw: String, to filePath: String = defaultPath) throws -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard URLIgnoreRule.parse(trimmed) != nil else {
            throw NSError(domain: "URLIgnoreList", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid URL or pattern: \(raw)"])
        }
        let fm = FileManager.default
        let dir = (filePath as NSString).deletingLastPathComponent
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)

        var content: String
        if fm.fileExists(atPath: filePath) {
            content = try String(contentsOfFile: filePath, encoding: .utf8)
        } else {
            content = defaultFileTemplate + "\n"
        }

        let existing = content.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if existing.contains(trimmed) { return false }

        if !content.isEmpty && !content.hasSuffix("\n") { content += "\n" }
        content += trimmed + "\n"
        try content.write(toFile: filePath, atomically: true, encoding: .utf8)
        return true
    }

    /// Removes a rule from the user's ignored-urls file (preserving comments and other lines).
    /// Returns true if removed, false if not present.
    @discardableResult
    static func removeRule(_ raw: String, from filePath: String = defaultPath) throws -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let fm = FileManager.default
        guard fm.fileExists(atPath: filePath) else { return false }

        let content = try String(contentsOfFile: filePath, encoding: .utf8)
        let hadTrailingNewline = content.hasSuffix("\n")
        var lines = content.components(separatedBy: "\n")
        if hadTrailingNewline, lines.last == "" { lines.removeLast() }

        var removed = false
        let kept = lines.filter { line in
            let candidate = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.hasPrefix("#") && candidate == trimmed {
                removed = true
                return false
            }
            return true
        }
        guard removed else { return false }

        let updated = kept.isEmpty ? "" : kept.joined(separator: "\n") + "\n"
        try updated.write(toFile: filePath, atomically: true, encoding: .utf8)
        return true
    }

    /// Adds a rule to this list (persisting to disk if file-backed).
    @discardableResult
    func addRule(_ raw: String) throws -> Bool {
        if let filePath {
            let added = try Self.addRule(raw, to: filePath)
            reloadIfNeeded()
            return added
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URLIgnoreRule.parse(trimmed) else {
            throw NSError(domain: "URLIgnoreList", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid URL or pattern: \(raw)"])
        }
        if staticRules.contains(where: { $0.description == trimmed }) { return false }
        staticRules.append(parsed)
        return true
    }

    /// Removes a rule from this list (persisting to disk if file-backed).
    @discardableResult
    func removeRule(_ raw: String) throws -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let filePath {
            let removed = try Self.removeRule(trimmed, from: filePath)
            reloadIfNeeded()
            return removed
        }
        let before = staticRules.count
        staticRules.removeAll { $0.description == trimmed }
        return staticRules.count != before
    }
}
