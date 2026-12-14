import Foundation

/// A single active mic-capturing frame reported by the Chrome extension.
struct ChromeMicSource: Equatable {
    let tabUrl: String
    let frameUrl: String?
}

/// Tracks which Chrome tabs/frames currently hold the mic so Chrome's CoreAudio
/// signal can be suppressed when every active tab is on an ignored URL.
struct ChromeMicTracker {
    let staleTimeout: TimeInterval
    let stopGracePeriod: TimeInterval
    private(set) var sources: [ChromeMicSource] = []
    private var lastActiveUpdate: Date?
    private var lastIgnoredOnlyAt: Date?

    init(staleTimeout: TimeInterval = 25, stopGracePeriod: TimeInterval = 5) {
        self.staleTimeout = staleTimeout
        self.stopGracePeriod = stopGracePeriod
    }

    mutating func update(sources newSources: [ChromeMicSource], now: Date, ignoreList: URLIgnoreList) {
        if newSources.isEmpty {
            // If we were actively suppressed right up until stop, anchor the CoreAudio wind-down grace period at `now`.
            if !sources.isEmpty, let last = lastActiveUpdate,
               now.timeIntervalSince(last) < staleTimeout,
               Self.allIgnored(sources, by: ignoreList) {
                lastIgnoredOnlyAt = now
            }
            sources = []
            lastActiveUpdate = nil
            return
        }
        sources = newSources
        lastActiveUpdate = now
        if Self.allIgnored(newSources, by: ignoreList) {
            lastIgnoredOnlyAt = now
        } else {
            lastIgnoredOnlyAt = nil
        }
    }

    /// Returns the suppressed tab URLs (or `[]` during the short post-stop grace period)
    /// when Chrome's mic should be suppressed, or `nil` when Chrome's mic should trigger normally.
    mutating func suppressedURLs(now: Date, ignoreList: URLIgnoreList) -> [String]? {
        if !sources.isEmpty, let last = lastActiveUpdate, now.timeIntervalSince(last) < staleTimeout {
            if Self.allIgnored(sources, by: ignoreList) {
                lastIgnoredOnlyAt = now
                return Array(Set(sources.map(\.tabUrl))).sorted()
            } else {
                lastIgnoredOnlyAt = nil
                return nil
            }
        }
        if sources.isEmpty, let lastIgnored = lastIgnoredOnlyAt,
           now.timeIntervalSince(lastIgnored) < stopGracePeriod {
            return []
        }
        return nil
    }

    static func allIgnored(_ sources: [ChromeMicSource], by ignoreList: URLIgnoreList) -> Bool {
        guard !sources.isEmpty else { return false }
        return sources.allSatisfy { src in
            ignoreList.isIgnored(src.tabUrl) || (src.frameUrl.map { ignoreList.isIgnored($0) } ?? false)
        }
    }
}
