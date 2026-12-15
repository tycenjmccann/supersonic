// The apps installed on this Mac, found by looking in the folders apps live
// in. Fast enough to do on demand (tens of milliseconds) and kept for a minute.
import AppKit
import Foundation

final class AppIndex: @unchecked Sendable {
    private let lock = NSLock()
    private var apps: [AppCandidate] = []
    private var builtAt: Date = .distantPast

    /// The list, rebuilt when older than a minute or when `fresh` is asked for
    /// (an app installed a moment ago should be found on the second try).
    func all(fresh: Bool = false) -> [AppCandidate] {
        lock.lock()
        defer { lock.unlock() }
        if fresh || apps.isEmpty || Date().timeIntervalSince(builtAt) > 60 {
            apps = Self.scan()
            builtAt = Date()
        }
        return apps
    }

    /// Folders to look in, most likely first. `deep` also looks one folder down
    /// (for example /Applications/Utilities, or a vendor's folder of apps).
    static func places() -> [(path: String, rank: Int, deep: Bool)] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            ("/Applications", 0, true),
            ("/System/Applications", 0, true),
            (home + "/Applications", 0, true),
            ("/System/Library/CoreServices/Applications", 2, false),
            ("/System/Library/CoreServices", 3, false),
        ]
    }

    static func scan() -> [AppCandidate] {
        var out: [AppCandidate] = []
        var seen = Set<String>()
        let fm = FileManager.default
        func add(_ path: String, rank: Int) {
            let real = (path as NSString).resolvingSymlinksInPath
            guard seen.insert(real).inserted else { return }
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            var other: [String] = []
            var bundleID = ""
            // The bundle's own names: "Code" for Visual Studio Code, a localised name where there is one.
            if let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist") {
                bundleID = info["CFBundleIdentifier"] as? String ?? ""
                for key in ["CFBundleDisplayName", "CFBundleName"] {
                    if let n = info[key] as? String, !n.isEmpty, n != name, !other.contains(n) { other.append(n) }
                }
            }
            let shown = fm.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
            if shown != name, !other.contains(shown) { other.append(shown) }
            out.append(AppCandidate(name: name, otherNames: other, bundleID: bundleID, path: path, placeRank: rank))
        }
        for place in places() {
            guard let items = try? fm.contentsOfDirectory(atPath: place.path) else { continue }
            for item in items.sorted() where !item.hasPrefix(".") {
                let path = place.path + "/" + item
                if item.hasSuffix(".app") {
                    add(path, rank: place.rank)
                } else if place.deep, let inner = try? fm.contentsOfDirectory(atPath: path) {
                    for sub in inner.sorted() where sub.hasSuffix(".app") { add(path + "/" + sub, rank: place.rank + 1) }
                }
            }
        }
        return out
    }
}
