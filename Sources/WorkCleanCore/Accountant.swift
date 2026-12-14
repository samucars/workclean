import Foundation

/// Space shared between several segments. It is only freed when every one of
/// them is removed, so no single item can claim it.
public struct Pool: Codable, Sendable, Equatable {
    public var segments: [Int32]
    public var bytes: Int64
}

/// A file whose data is shared with other files (APFS clone or hard link).
struct SharedSample {
    var key: UInt64
    /// Total number of files on the volume sharing this data.
    var refs: UInt32
    var segment: Int32
    var bytes: Int64
    var hardLink: Bool
}

/// Works out how much space deleting things would really free.
///
/// Package managers on APFS do not copy packages into `node_modules`: they
/// clone them, so twenty worktrees can show 1 GB each while using 1 GB in
/// total. Shared data is freed only when its last reference goes away, so the
/// accountant counts, for every piece of shared data, how many of its
/// references live inside the scanned segments. A *segment* is a set of files
/// that is always deleted together (the `node_modules` of one checkout, the
/// rest of a worktree, one cache).
final class Accountant {
    struct Totals {
        /// Allocated bytes per segment, as `du` would report them.
        var apparent: [Int64]
        /// Bytes freed by removing that segment alone.
        var exclusive: [Int64]
        var pools: [Pool]
    }

    private struct Group {
        var set: Int32
        var seen: UInt32
        var refs: UInt32
        var bytes: Int64
    }

    private let lock = NSLock()
    private var apparent: [Int64] = []
    private var exclusive: [Int64] = []
    private var clones: [UInt64: Group] = [:]
    private var hardLinks: [UInt64: Group] = [:]
    // Sets of segments are interned: many files share the same few combinations.
    private var sets: [[Int32]] = []
    private var setIDs: [[Int32]: Int32] = [:]
    private var unions: [UInt64: Int32] = [:]

    func newSegment() -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        apparent.append(0)
        exclusive.append(0)
        return Int32(apparent.count - 1)
    }

    func add(segment: Int32, apparent bytes: Int64, exclusive own: Int64) {
        lock.lock()
        apparent[Int(segment)] += bytes
        exclusive[Int(segment)] += own
        lock.unlock()
    }

    func add(_ samples: [SharedSample]) {
        guard !samples.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        for sample in samples {
            if sample.hardLink {
                record(sample, in: &hardLinks)
            } else {
                record(sample, in: &clones)
            }
        }
    }

    private func record(_ sample: SharedSample, in table: inout [UInt64: Group]) {
        if var group = table[sample.key] {
            group.seen += 1
            group.set = union(group.set, sample.segment)
            group.bytes = max(group.bytes, sample.bytes)
            group.refs = max(group.refs, sample.refs)
            table[sample.key] = group
        } else {
            table[sample.key] = Group(set: intern([sample.segment]), seen: 1, refs: sample.refs, bytes: sample.bytes)
        }
    }

    private func intern(_ segments: [Int32]) -> Int32 {
        if let id = setIDs[segments] { return id }
        let id = Int32(sets.count)
        sets.append(segments)
        setIDs[segments] = id
        return id
    }

    private func union(_ set: Int32, _ segment: Int32) -> Int32 {
        let key = UInt64(UInt32(bitPattern: set)) << 32 | UInt64(UInt32(bitPattern: segment))
        if let id = unions[key] { return id }
        var segments = sets[Int(set)]
        var id = set
        if !segments.contains(segment) {
            segments.append(segment)
            segments.sort()
            id = intern(segments)
        }
        unions[key] = id
        return id
    }

    /// Settles the accounts and releases the working tables.
    func finish() -> Totals {
        lock.lock()
        defer { lock.unlock() }
        var pooled: [Int32: Int64] = [:]
        for table in [clones, hardLinks] {
            // Data with a reference outside the scanned segments stays on disk
            // whatever is removed here, so it counts for nobody.
            for group in table.values where group.seen >= group.refs {
                let segments = sets[Int(group.set)]
                if segments.count == 1 {
                    exclusive[Int(segments[0])] += group.bytes
                } else {
                    pooled[group.set, default: 0] += group.bytes
                }
            }
        }
        let pools = pooled
            .map { Pool(segments: sets[Int($0.key)], bytes: $0.value) }
            .sorted { $0.bytes > $1.bytes }
        let totals = Totals(apparent: apparent, exclusive: exclusive, pools: pools)
        clones = [:]
        hardLinks = [:]
        sets = []
        setIDs = [:]
        unions = [:]
        return totals
    }
}
