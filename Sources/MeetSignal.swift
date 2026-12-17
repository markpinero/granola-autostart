import Foundation
import Network

/// HTTP listener for the bundled Chrome extension:
/// - `POST /meet`: heartbeat while in a Google Meet call (ignored if the tab URL is excluded)
/// - `POST /chrome-mic`: active Chrome mic-capturing tab URLs so MicSignal can ignore excluded URLs
/// - `GET /ignored-urls[?url=...]`: list ignored URL rules (and optionally check a URL)
/// - `POST /ignored-urls`: add an ignored URL rule
/// - `POST /ignored-urls/remove`: remove an ignored URL rule
final class MeetSignal: Signal {
    struct HTTPRequest: Equatable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    struct HTTPResponse {
        let status: String
        let jsonBody: [String: Any]?

        init(status: String, jsonBody: [String: Any]? = nil) {
            self.status = status
            self.jsonBody = jsonBody
        }
    }

    let name = "meet"
    let token: String
    let ignoreList: URLIgnoreList
    private var lastBeat: Date?
    private var lastIgnoredMeetURL: String?
    private var chromeMic = ChromeMicTracker()
    private let listener: NWListener

    static func parseHTTPRequest(_ data: Data) -> (request: HTTPRequest, contentLength: Int)? {
        let sep = Data("\r\n\r\n".utf8)
        guard let range = data.range(of: sep),
              let head = String(data: data[..<range.lowerBound], encoding: .utf8) else {
            return nil
        }
        let lines = head.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let kv = line.split(separator: ":", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let key = kv[0].trimmingCharacters(in: .whitespaces).lowercased()
            let val = kv[1].trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }
        let contentLength = headers["content-length"].flatMap { Int($0) } ?? 0
        let body = Data(data[range.upperBound...])
        let req = HTTPRequest(method: String(parts[0]), path: String(parts[1]), headers: headers, body: body)
        return (req, max(0, contentLength))
    }

    static func parsePathAndQuery(_ rawPath: String) -> (path: String, query: [String: String]) {
        guard let comps = URLComponents(string: "http://127.0.0.1" + rawPath) else {
            return (rawPath, [:])
        }
        var query: [String: String] = [:]
        for item in comps.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }
        return (comps.path, query)
    }

    static func authorized(requestHead: String, token: String) -> Bool {
        guard !token.isEmpty,
              let parsed = parseHTTPRequest(Data(requestHead.utf8)) else { return false }
        let req = parsed.request
        let (path, _) = parsePathAndQuery(req.path)
        let allowedRoute =
            (req.method == "POST" && (path == "/meet" || path == "/chrome-mic" || path == "/ignored-urls" || path == "/ignored-urls/remove")) ||
            (req.method == "GET" && path == "/ignored-urls")
        guard allowedRoute else { return false }
        return req.headers["x-autostart-token"] == token
    }

    static func parseMeetURL(from body: Data) -> String? {
        guard !body.isEmpty,
              let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let url = obj["url"] as? String, !url.isEmpty else {
            return nil
        }
        return url
    }

    static func parseRule(from body: Data) -> String? {
        guard !body.isEmpty,
              let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let rule = obj["rule"] as? String else {
            return nil
        }
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func ignoredURLsPayload(
        ignoreList: URLIgnoreList,
        checkURL: String? = nil,
        extensionMode: ExtensionMode = currentExtensionMode()
    ) -> [String: Any] {
        var payload: [String: Any] = [
            "rules": ignoreList.userRules.map(\.description),
            "builtIn": URLIgnoreList.builtInDescriptions,
            "extensionMode": extensionMode.label,
        ]
        if let checkURL, !checkURL.isEmpty {
            if let match = ignoreList.matchingDetail(for: checkURL) {
                payload["match"] = [
                    "url": checkURL,
                    "ignored": true,
                    "rule": match.rule,
                    "builtIn": match.builtIn,
                ]
            } else {
                payload["match"] = [
                    "url": checkURL,
                    "ignored": false,
                ]
            }
        }
        return payload
    }

    static func route(
        _ req: HTTPRequest,
        token: String,
        ignoreList: URLIgnoreList,
        extensionMode: ExtensionMode = currentExtensionMode(),
        onMeet: (String?) -> Void = { _ in },
        onChromeMic: ([ChromeMicSource]) -> Void = { _ in },
        onLog: (String) -> Void = { log($0) }
    ) -> HTTPResponse {
        guard !token.isEmpty, req.headers["x-autostart-token"] == token else {
            return HTTPResponse(status: "403 Forbidden", jsonBody: ["error": "Forbidden"])
        }
        let (path, query) = parsePathAndQuery(req.path)
        switch (req.method, path) {
        case ("POST", "/meet"):
            onMeet(parseMeetURL(from: req.body))
            return HTTPResponse(status: "204 No Content")
        case ("POST", "/chrome-mic"):
            guard let sources = parseChromeMicSources(from: req.body) else {
                return HTTPResponse(status: "400 Bad Request", jsonBody: ["error": "Invalid chrome-mic payload"])
            }
            onChromeMic(sources)
            return HTTPResponse(status: "204 No Content")
        case ("GET", "/ignored-urls"):
            let payload = ignoredURLsPayload(
                ignoreList: ignoreList,
                checkURL: query["url"],
                extensionMode: extensionMode
            )
            return HTTPResponse(status: "200 OK", jsonBody: payload)
        case ("POST", "/ignored-urls"):
            guard let rule = parseRule(from: req.body) else {
                return HTTPResponse(status: "400 Bad Request", jsonBody: ["error": "Missing URL or pattern"])
            }
            do {
                let added = try ignoreList.addRule(rule)
                if added { onLog("added ignored url (\(rule))") }
                var payload = ignoredURLsPayload(ignoreList: ignoreList, checkURL: query["url"], extensionMode: extensionMode)
                payload["added"] = added
                payload["rule"] = rule
                return HTTPResponse(status: "200 OK", jsonBody: payload)
            } catch {
                return HTTPResponse(status: "400 Bad Request", jsonBody: ["error": error.localizedDescription])
            }
        case ("POST", "/ignored-urls/remove"):
            guard let rule = parseRule(from: req.body) else {
                return HTTPResponse(status: "400 Bad Request", jsonBody: ["error": "Missing URL or pattern"])
            }
            do {
                let removed = try ignoreList.removeRule(rule)
                if removed { onLog("removed ignored url (\(rule))") }
                var payload = ignoredURLsPayload(ignoreList: ignoreList, checkURL: query["url"], extensionMode: extensionMode)
                payload["removed"] = removed
                payload["rule"] = rule
                return HTTPResponse(status: "200 OK", jsonBody: payload)
            } catch {
                return HTTPResponse(status: "500 Internal Server Error", jsonBody: ["error": error.localizedDescription])
            }
        default:
            let knownPaths: Set<String> = ["/meet", "/chrome-mic", "/ignored-urls", "/ignored-urls/remove"]
            if knownPaths.contains(path) {
                return HTTPResponse(status: "405 Method Not Allowed", jsonBody: ["error": "Method not allowed"])
            }
            return HTTPResponse(status: "404 Not Found", jsonBody: ["error": "Not found"])
        }
    }

    static func parseChromeMicSources(from body: Data) -> [ChromeMicSource]? {
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let rawList = obj["sources"] as? [[String: Any]] else {
            return nil
        }
        return rawList.compactMap { item in
            guard let tabUrl = item["tabUrl"] as? String, !tabUrl.isEmpty else { return nil }
            let frameUrl = (item["frameUrl"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return ChromeMicSource(tabUrl: tabUrl, frameUrl: frameUrl)
        }
    }

    init(port: UInt16 = 47615, token: String, ignoreList: URLIgnoreList = URLIgnoreList()) throws {
        self.token = token
        self.ignoreList = ignoreList
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        listener.stateUpdateHandler = { state in
            // Exit so launchd's KeepAlive retries; staying up would leave Meet silently dead.
            if case .failed(let e) = state { log("meet listener failed, exiting: \(e)"); exit(1) }
        }
        listener.start(queue: .main)
    }

    func isActive(now: Date) -> Bool {
        guard let b = lastBeat else { return false }
        return now.timeIntervalSince(b) < 20
    }

    func chromeMicSuppressedURLs(now: Date) -> [String]? {
        chromeMic.suppressedURLs(now: now, ignoreList: ignoreList)
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: .main)
        receive(conn, buffer: Data())
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        let maxBytes = 65_536
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            var acc = buffer
            if let data { acc.append(data) }

            if let parsed = Self.parseHTTPRequest(acc) {
                let targetLen = min(parsed.contentLength, maxBytes)
                if parsed.request.body.count >= targetLen || isComplete || error != nil || acc.count >= maxBytes {
                    let body = Data(parsed.request.body.prefix(targetLen))
                    let req = HTTPRequest(method: parsed.request.method, path: parsed.request.path, headers: parsed.request.headers, body: body)
                    self.respond(conn, response: self.dispatch(req))
                    return
                }
            } else if isComplete || error != nil || acc.count >= maxBytes {
                self.respond(conn, response: HTTPResponse(status: "400 Bad Request"))
                return
            }
            self.receive(conn, buffer: acc)
        }
    }

    private func dispatch(_ req: HTTPRequest) -> HTTPResponse {
        Self.route(
            req,
            token: token,
            ignoreList: ignoreList,
            onMeet: { url in
                if let url, ignoreList.isIgnored(url) {
                    if lastIgnoredMeetURL != url {
                        lastIgnoredMeetURL = url
                        log("ignored meet (\(url))")
                    }
                    return
                }
                lastIgnoredMeetURL = nil
                lastBeat = Date()
            },
            onChromeMic: { sources in
                chromeMic.update(sources: sources, now: Date(), ignoreList: ignoreList)
            }
        )
    }

    private func respond(_ conn: NWConnection, response: HTTPResponse) {
        if let jsonBody = response.jsonBody,
           let body = try? JSONSerialization.data(withJSONObject: jsonBody) {
            let head = "HTTP/1.1 \(response.status)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            var payload = Data(head.utf8)
            payload.append(body)
            conn.send(content: payload, completion: .contentProcessed { _ in conn.cancel() })
        } else {
            let resp = "HTTP/1.1 \(response.status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
        }
    }
}
