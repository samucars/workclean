import Foundation

/// What a scan found, as plain data that can be stored and shown later.
///
/// A front end that does not keep the scanning process alive (the menu bar
/// app scans in a short-lived helper) saves one of these and lists it. It is
/// deliberately not a `ScanResult`: a `Cleaner` does not take it, so cleaning
/// something listed here always means scanning again first.
public struct ScanSnapshot: Codable, Sendable {
    public static let currentVersion = 1

    /// Layout of the stored file; a file with another version is ignored.
    public var version = ScanSnapshot.currentVersion
    /// The scan's items in the scan's order. `targets` is left out: it can
    /// be long and is only needed for cleaning.
    public var items: [Item]
    public var pools: [Pool]
    public var segmentExclusive: [Int64]
    public var roots: [String]
    public var finishedAt: Date
    public var duration: TimeInterval
    public var filesSeen: Int
    public var volumeFree: Int64
    public var volumeTotal: Int64

    public init(_ scan: ScanResult) {
        items = scan.items.map { item in
            var item = item
            item.targets = []
            return item
        }
        pools = scan.pools
        segmentExclusive = scan.segmentExclusive
        roots = scan.roots
        finishedAt = scan.finishedAt
        duration = scan.duration
        filesSeen = scan.filesSeen
        volumeFree = scan.volumeFree
        volumeTotal = scan.volumeTotal
    }

    /// Same answer as `ScanResult.reclaimable` gave when the scan was made.
    public func reclaimable<S: Sequence>(_ ids: S) -> Int64 where S.Element == String {
        // The scan's own arithmetic, on a value that never leaves this function.
        var scan = ScanResult()
        scan.items = items
        scan.pools = pools
        scan.segmentExclusive = segmentExclusive
        return scan.reclaimable(ids)
    }

    public func item(id: String) -> Item? { items.first { $0.id == id } }

    public var suggestedIDs: [String] { items.filter(\.suggested).map(\.id) }

    /// Everything that can be cleaned without losing work.
    public var safeIDs: [String] { items.filter { !$0.isRisky }.map(\.id) }

    /// Forgets items that were cleaned, and the items inside them. The
    /// remaining figures stay as the scan measured them.
    public mutating func remove<S: Sequence>(ids: S) where S.Element == String {
        let gone = Set(ids)
        items.removeAll { gone.contains($0.id) || $0.parentID.map(gone.contains) == true }
    }

    /// The stored snapshot; nil when there is none or it cannot be read.
    public static func load(from url: URL) -> ScanSnapshot? {
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(ScanSnapshot.self, from: data),
              snapshot.version == currentVersion else { return nil }
        return snapshot
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
