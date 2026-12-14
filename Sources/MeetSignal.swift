import Foundation
import Network

/// HTTP listener for the bundled Chrome extension:
/// - `POST /meet`: heartbeat while in a Google Meet call (ignored if the tab URL is excluded)
/// - `POST /chrome-mic`: active Chrome mic-capturing tab URLs so MicSignal can ignore excluded URLs
final class MeetSignal: Signal {
    struct HTTPRequest: Equatable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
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

    static func authorized(requestHead: String, token: String) -> Bool {
        guard !token.isEmpty,
              let parsed = parseHTTPRequest(Data(requestHead.utf8)) else { return false }
        let req = parsed.request
        guard req.method == "POST", req.path == "/meet" || req.path == "/chrome-mic" else { return false }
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
                    self.respond(conn, status: self.dispatch(req))
                    return
                }
            } else if isComplete || error != nil || acc.count >= maxBytes {
                self.respond(conn, status: "400 Bad Request")
                return
            }
            self.receive(conn, buffer: acc)
        }
    }

    private func dispatch(_ req: HTTPRequest) -> String {
        guard !token.isEmpty, req.headers["x-autostart-token"] == token else {
            return "403 Forbidden"
        }
        guard req.method == "POST" else { return "403 Forbidden" }
        switch req.path {
        case "/meet":
            if let url = Self.parseMeetURL(from: req.body), ignoreList.isIgnored(url) {
                if lastIgnoredMeetURL != url {
                    lastIgnoredMeetURL = url
                    log("ignored meet (\(url))")
                }
                return "204 No Content"
            }
            lastIgnoredMeetURL = nil
            lastBeat = Date()
            return "204 No Content"
        case "/chrome-mic":
            guard let sources = Self.parseChromeMicSources(from: req.body) else {
                return "400 Bad Request"
            }
            chromeMic.update(sources: sources, now: Date(), ignoreList: ignoreList)
            return "204 No Content"
        default:
            return "404 Not Found"
        }
    }

    private func respond(_ conn: NWConnection, status: String) {
        let resp = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
    }
}
