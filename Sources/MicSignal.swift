import CoreAudio
import Foundation

/// Active while an allowed call app is capturing from any input device.
final class MicSignal: Signal {
    static let defaultAllowed: Set<String> = [
        "us.zoom.", "com.google.Chrome", "com.microsoft.teams",
        "com.tinyspeck.slackmacgap", "com.apple.FaceTime",
    ]
    static let chromePrefix = "com.google.Chrome"

    let name = "mic"
    let allowed: Set<String>
    private let chromeSuppressed: (Date) -> [String]?
    private var lastLoggedSuppressed: [String]?

    init(
        allowed: Set<String> = MicSignal.defaultAllowed,
        chromeSuppressed: @escaping (Date) -> [String]? = { _ in nil }
    ) {
        self.allowed = allowed
        self.chromeSuppressed = chromeSuppressed
    }

    static func matches(bundleID: String, allowed: Set<String>) -> Bool {
        allowed.contains { bundleID.hasPrefix($0) }
    }

    static func activeMatchingBundleIDs(
        _ inputBundles: [String],
        allowed: Set<String>,
        suppressChrome: Bool
    ) -> [String] {
        inputBundles.filter { id in
            guard matches(bundleID: id, allowed: allowed) else { return false }
            if suppressChrome && id.hasPrefix(chromePrefix) { return false }
            return true
        }
    }

    func isActive(now: Date) -> Bool {
        let inputs = Self.inputBundleIDs()
        let chromeUsingMic = inputs.contains { $0.hasPrefix(Self.chromePrefix) }
        let suppressedURLs = chromeUsingMic ? chromeSuppressed(now) : nil
        if let urls = suppressedURLs {
            if !urls.isEmpty && lastLoggedSuppressed != urls {
                lastLoggedSuppressed = urls
                log("ignored chrome mic (\(urls.joined(separator: ", ")))")
            }
        } else {
            lastLoggedSuppressed = nil
        }
        return !Self.activeMatchingBundleIDs(inputs, allowed: allowed, suppressChrome: suppressedURLs != nil).isEmpty
    }

    static func inputBundleIDs() -> [String] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var running: UInt32 = 0
            var rsize = UInt32(MemoryLayout<UInt32>.size)
            var raddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningInput,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(id, &raddr, 0, nil, &rsize, &running) == noErr, running != 0 else { return nil }
            var bundle: Unmanaged<CFString>?
            var bsize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var baddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyBundleID,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(id, &baddr, 0, nil, &bsize, &bundle) == noErr,
                  let b = bundle?.takeRetainedValue() else { return nil }
            return b as String
        }
    }
}
