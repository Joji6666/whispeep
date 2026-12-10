import Foundation

/// Deletes the compiled-model caches left behind by previous app installs.
///
/// Core ML keeps a compiled copy of every model it loads under
/// `Library/Caches/<bundle-id>/com.apple.e5rt.e5bundlecache/<os>/<hash>`, keyed by a
/// hash of the model file. A new build changes that key, so **each install writes a
/// fresh copy and never removes the old one**. Measured on an iPhone 17
/// (2026-12-10): three copies of the Whisper bundle at 426.2MB each — 1,279MB of
/// cache for a 638MB model, 852MB of it dead weight from earlier installs.
///
/// A pruned entry only costs one slow load (Core ML recompiles it), so dropping
/// stale copies is always safe. Entries are grouped by write time — one install
/// writes its bundles within seconds — and only the newest group is kept.
enum ModelCachePruner {

    /// One install writes its bundles within seconds of each other, so anything
    /// this much older than the newest entry is a leftover from an earlier install.
    static let generationWindow: TimeInterval = 10 * 60

    /// Never touch anything this fresh — a load may still be writing it. A model
    /// load takes under a minute, so two is already generous.
    static let protectRecent: TimeInterval = 2 * 60

    /// - Returns: bytes freed, for the debug log.
    @discardableResult
    static func prune(now: Date = Date()) -> Int64 {
        let manager = FileManager.default
        guard let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return 0
        }

        var entries: [(url: URL, bytes: Int64, modified: Date)] = []
        for root in roots(under: caches) {
            let builds = (try? manager.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey]
            )) ?? []
            for build in builds {
                let bundles = (try? manager.contentsOfDirectory(
                    at: build, includingPropertiesForKeys: [.contentModificationDateKey]
                )) ?? []
                for bundle in bundles {
                    let values = try? bundle.resourceValues(forKeys: [.contentModificationDateKey])
                    entries.append(
                        (bundle, size(of: bundle), values?.contentModificationDate ?? .distantPast)
                    )
                }
            }
        }

        guard let newest = entries.map(\.modified).max() else { return 0 }
        let cutoff = newest.addingTimeInterval(-generationWindow)

        var freed: Int64 = 0
        for entry in entries where entry.modified < cutoff
            && now.timeIntervalSince(entry.modified) > protectRecent {
            try? manager.removeItem(at: entry.url)
            freed += entry.bytes
        }

        if freed > 0 {
            let line = "cache: 오래된 모델 캐시 \(freed / 1_000_000)MB 정리"
            FileHandle.standardError.write(Data((line + "\n").utf8))
            #if DEBUG
            DebugLog.write(line)
            #endif
        }
        return freed
    }

    /// Deletes **every** compiled copy, not just the stale ones.
    ///
    /// Reachable only through `-whispeep.reset-model-cache`. Two reasons it exists:
    /// a compile that was killed halfway leaves an entry that looks current but is
    /// not, and a corrupt cache is indistinguishable from a good one by mtime. The
    /// cost is one slow load; the alternative is guessing why every load dies.
    @discardableResult
    static func reset() -> Int64 {
        let manager = FileManager.default
        guard let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return 0
        }
        var freed: Int64 = 0
        for root in roots(under: caches) {
            freed += size(of: root)
            try? manager.removeItem(at: root)
        }
        #if DEBUG
        DebugLog.write("cache: 전체 삭제 \(freed / 1_000_000)MB")
        #endif
        return freed
    }

    private static func roots(under caches: URL) -> [URL] {        let bundleId = Bundle.main.bundleIdentifier ?? "com.whispeep.app"
        return [
            caches.appendingPathComponent(bundleId).appendingPathComponent("com.apple.e5rt.e5bundlecache"),
            caches.appendingPathComponent("com.apple.e5rt.e5bundlecache"),
        ].filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func size(of url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }

        var total: Int64 = 0
        for case let file as URL in enumerator {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}
